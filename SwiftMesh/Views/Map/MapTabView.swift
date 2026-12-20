//
//  MapTabView.swift
//  SwiftMesh
//
//  Node map, own-location sharing, repeater layer, distance/bearing, and
//  Fresnel/line-of-sight analysis (Phase 4). Two coverage views: each
//  contact marker is still colored by the best signal quality recorded for
//  it (from received message SNR) for an at-a-glance per-node read, and
//  "Record Signal Heatmap" builds a real wardriving-style coverage map by
//  pairing the phone's own GPS (there's no location in the RX-log packets
//  themselves) with the SNR of every packet the radio physically hears —
//  see HeatmapSample/HeatmapGrid and MessagingCenter.recordHeatmapSampleIfNeeded.
//  No "upload to community map" either: checked the actual options
//  (MeshMapper's Coverage API, mapme.sh,
//  the open-source meshcore-coverage-map project) and none offers a
//  self-service, documented, third-party-app-friendly submission path —
//  MeshMapper's upload side is an admin-only CSV import, mapme.sh has no
//  public API at all, and the open-source option is an unauthenticated,
//  unversioned WebSocket protocol against an unverified free-tier host.
//  Wiring into any of those would trade an honest gap for a silently
//  fragile integration, so this was left out rather than guessed at.
//  Rendering always goes through MeshMapView (an MKMapView wrapper), for
//  both live and offline (MBTiles) modes — confirmed live at 1,035 plotted
//  contacts on one profile, SwiftUI's native `Map`/`Marker` has no
//  annotation-clustering API at all, and was stalling Core Animation's
//  layer commit for multiple seconds compositing every marker on every
//  interaction. MKMapView's clustering (see MeshMapView) collapses
//  overlapping markers into a single badge, which SwiftUI's Map cannot do
//  regardless of tile source. "Pre-cache Visible Area" nudges MapKit's own
//  opportunistic tile cache via `MKMapSnapshotter` for the visible region
//  MeshMapView reports back; disabled while an offline pack is active,
//  since it would warm a cache nothing renders through in that mode.
//  Settings > Map's "Reopen Offline Map Automatically" toggle
//  (mapPrefersOfflineOnLaunch) governs whether the last-selected pack is
//  restored on appear (loadActivePackIfNeeded) or the tab always starts
//  in live/online mode, leaving pack selection to Map Options each time.
//

import SwiftUI
import SwiftData
import MapKit
import MeshCore

struct MapActivity: Equatable {
    let visible: Bool
    let background: Bool

    var displaying: Bool { visible && !background }
    func pollsHeardNodes(_ source: MapNodeSource) -> Bool { displaying && source != .contacts }
    func needsLocation(showOwn: Bool, track: Bool, heatmap: Bool) -> Bool {
        track || heatmap || (displaying && showOwn)
    }
}

struct MapTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var mapVisible = false
    private var activity: MapActivity {
        MapActivity(visible: mapVisible, background: scenePhase == .background)
    }

    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(\.modelContext) private var modelContext

    @Query private var contacts: [PersistedContact]
    @Query private var waypoints: [MapWaypoint]
    @Query private var trackPoints: [LocationTrackPoint]
    @Query private var heatmapSamples: [HeatmapSample]
    private var location: LocationManager { LocationManager.shared }
    /// Same setting as the Device tab's "Update companion from this
    /// device's GPS" — one source of truth, two entry points. This used to
    /// be a view-local `@State` that only switched the phone's GPS on and
    /// never sent anything to the node, so "Share My Location" was a no-op
    /// (and forgot itself every time the tab was rebuilt).
    @AppStorage(CompanionGPSPusher.autoUpdateEnabledKey) private var isSharingLocation = false
    @AppStorage("showOwnLocationOnMap") private var showsOwnLocation = true
    @State private var showRepeatersOnly = false
    @AppStorage(MapNodeSource.storageKey) private var nodeSourceRaw = MapNodeSource.all.rawValue
    /// Snapshot of HeardNodeDirectory (not observable), refreshed when its
    /// revision changes — see the `.task` on the map.
    @State private var heardEntries: [HeardNodeDirectory.Entry] = []
    @State private var selectedContact: PersistedContact?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var usesSidePanel: Bool {
        PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
    }
    /// Reported up by MeshMapView on every camera move — the one thing a
    /// plain MKMapView doesn't hand over automatically the way SwiftUI's
    /// Map used to via MapCameraPosition. Only consumed by
    /// prewarmVisibleArea() below.
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var recenterRequest = UUID()
    @State private var needsRecentering = false
    @State private var isPrewarming = false
    @State private var showingMBTilesImporter = false
    @State private var offlinePacks: [URL] = []
    @AppStorage("activeOfflineMapPackPath") private var activeOfflineMapPackPath = ""
    @AppStorage("mapPrefersOfflineOnLaunch") private var prefersOfflineOnLaunch = true
    @AppStorage("activeBasemapName") private var activeBasemapName = ""
    @AppStorage("activeBasemapURLTemplate") private var activeBasemapURLTemplate = ""
    @State private var activeOverlay: MKTileOverlay?
    private var usingOfflinePack: Bool {
        activeOverlay is MBTilesOverlay || (prefersOfflineOnLaunch && !activeOfflineMapPackPath.isEmpty)
    }
    @State private var customTileSources: [CustomTileSource] = []
    @State private var showingAddCustomTileSource = false
    /// The region being downloaded for offline use (sheet shown while set).
    @State private var downloadRegion: DownloadRegion?
    @State private var importError: String?
    @State private var exportedWaypointsURL: URL?
    @State private var showingWaypointManager = false
    @State private var isRecordingTrack = false
    @State private var showingTrackClearConfirmation = false
    @AppStorage("isRecordingSignalHeatmap") private var isRecordingHeatmap = false
    @AppStorage("showSignalHeatmapOverlay") private var showHeatmapOverlay = false
    @AppStorage("showLiveTrafficOverlay") private var showLiveTraffic = false
    /// On: lines fade out over a few seconds. Off: they stay until cleared or
    /// `LiveTraffic.retention` passes.
    @AppStorage("fadeLiveTrafficLines") private var fadeLiveTraffic = true
    @State private var showingHeatmapClearConfirmation = false
    @State private var showingMeshCoreMapConsent = false
    @State private var showingMeshWideConsent = false
    @State private var showingMeshWideSource = false
    /// Bumped when the feed source changes, so the reader reconnects.
    @State private var meshWideSourceRevision = 0
    @AppStorage(MeshWideTrafficService.enabledKey) private var showMeshWideTraffic = false
    @AppStorage(MeshCoreMapDirectory.enabledKey) private var useMeshCoreMap = false
    @State private var cachedHeatmapCells: [HeatmapGrid.Cell] = []
    /// Mirrors trackPoints/heatmapSamples emptiness, but only actually
    /// changes value on a real empty<->non-empty transition (SwiftUI skips
    /// a @State write that doesn't change the value). MapOptionsMenu binds
    /// to these instead of the live @Query arrays so recording a new track
    /// point or heatmap sample while the menu is open doesn't touch any of
    /// its tracked dependencies — see MapOptionsMenu's own doc comment.
    @State private var hasTrackPoints = false
    @State private var hasHeatmapSamples = false
    @State private var isMeasuring = false
    @State private var measurePoints: [CLLocationCoordinate2D] = []

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        _waypoints = Query(filter: #Predicate<MapWaypoint> { $0.deviceProfileID == profileID }, sort: \MapWaypoint.createdAt)
        _trackPoints = Query(filter: #Predicate<LocationTrackPoint> { $0.deviceProfileID == profileID }, sort: \LocationTrackPoint.recordedAt)
        _heatmapSamples = Query(filter: #Predicate<HeatmapSample> { $0.deviceProfileID == profileID })
    }

    /// What MeshCoreMapDirectory filters the MeshCore map for: the
    /// connected node's position (else this device's) and its radio
    /// settings. Nil until both are known.
    private var meshCoreMapFilter: MeshCoreMapDirectory.Filter? {
        guard let info = connection.selfInfo, info.radioFrequency > 0 else { return nil }
        let nodeHasPosition = info.latitude != 0 || info.longitude != 0
        guard let center = nodeHasPosition
            ? (info.latitude, info.longitude)
            // Rounded to 0.1° (~10 km): the filter spans hundreds of km, and
            // passing every GPS jitter on rebuilt the open Map Options menu.
            : location.currentLocation.map({ (($0.latitude * 10).rounded() / 10, ($0.longitude * 10).rounded() / 10) }) else { return nil }
        return MeshCoreMapDirectory.Filter(
            latitude: center.0, longitude: center.1,
            frequencyMHz: info.radioFrequency, bandwidthKHz: info.radioBandwidth,
            spreadingFactor: Int(info.radioSpreadingFactor),
            radiusKm: showMeshWideTraffic && showLiveTraffic ? MeshCoreMapDirectory.meshWideRadiusKm : MeshCoreMapDirectory.radiusKm
        )
    }

    /// The last path trace (Diagnostics > Tools > Trace Path), drawn hop by
    /// hop from the connected node to the traced contact.
    private var traceRouteSegments: [TraceRoute.Segment] {
        guard let trace = services.diagnostics.lastTrace else { return [] }
        let located = contacts.filter { $0.latitude != 0 || $0.longitude != 0 }
        func point(_ contact: PersistedContact) -> TraceRoute.Point {
            TraceRoute.Point(latitude: contact.latitude, longitude: contact.longitude)
        }
        let origin = connection.selfInfo.flatMap { info -> TraceRoute.Point? in
            info.latitude == 0 && info.longitude == 0 ? nil : TraceRoute.Point(latitude: info.latitude, longitude: info.longitude)
        }
        let targetHex = services.diagnostics.lastTraceTargetKeyHex?.lowercased()
        let target = located.first { $0.publicKeyHex.lowercased() == targetHex }.map(point)
        let index = RepeaterIndexCache.shared.index(for: contacts)
        let estimates = MeshCoreMapDirectory.isEnabled
        return TraceRoute.segments(trace: trace, origin: origin, target: target) { hash, previous in
            MapHopLocator.locate(hash, in: index, after: previous, allowEstimates: estimates)
        }
    }

    private var nodeSource: MapNodeSource { MapNodeSource(rawValue: nodeSourceRaw) ?? .all }

    private var visibleContacts: [PersistedContact] {
        guard nodeSource != .heard else { return [] }
        return contacts.filter { contact in
            contact.hasLocation && (!showRepeatersOnly || contact.typeRawValue != ContactType.chat.rawValue)
        }
    }

    /// Heard nodes with a position that aren't already shown as contacts
    /// (a contact wins: it has a page, SNR color and actions).
    private var visibleHeardNodes: [HeardNodeDirectory.Entry] {
        guard nodeSource != .contacts else { return [] }
        let contactKeys = Set(contacts.map { $0.publicKeyHex.lowercased() })
        return heardEntries.filter { entry in
            entry.latitude != nil && entry.longitude != nil
                && !contactKeys.contains(entry.publicKeyHex)
                && (!showRepeatersOnly || entry.typeRawValue != ContactType.chat.rawValue)
        }
    }

    /// MeshMapView rebuilds heatmap overlay circles wholesale on every
    /// update (see its own doc comment); recording keeps running in the
    /// background regardless of which tab is visible, so this bounds that
    /// cost regardless of how much has been recorded. Sorted by id first,
    /// so the SAME subset renders each time rather than an arbitrary one
    /// jittering in and out as this recomputes.
    private static let maxRenderedHeatmapCells = 300

    private func updateHeatmapCells() {
        let cells = HeatmapGrid.cells(from: heatmapSamples)
        cachedHeatmapCells = cells.count > Self.maxRenderedHeatmapCells
            ? Array(cells.sorted { $0.id < $1.id }.prefix(Self.maxRenderedHeatmapCells))
            : cells
    }

    @ViewBuilder private var mapSurface: some View {
        if usingOfflinePack && activeOverlay == nil {
            VStack {
                Text("Offline map unavailable")
                Button("Retry") { loadActivePackIfNeeded() }
                Button("Use Live Map") { setActivePack(nil) }
            }
        } else {
            MapContentView(
                displaying: activity.displaying,
                connection: connection,
                overlay: activeOverlay,
                contacts: visibleContacts,
                heardNodes: visibleHeardNodes,
                waypoints: waypoints,
                trackPoints: trackPoints,
                heatmapCells: cachedHeatmapCells,
                showHeatmapOverlay: showHeatmapOverlay,
                showsOwnLocation: showsOwnLocation,
                recenterRequest: recenterRequest,
                markerIcon: markerIcon,
                markerColor: { qualityColor(for: $0) },
                heatmapColor: heatmapColor,
                routeSegments: traceRouteSegments,
                clearRoute: { services.diagnostics.clearLastTrace() },
                diagnostics: services.diagnostics,
                allContacts: contacts,
                selectedContact: $selectedContact,
                visibleRegion: $visibleRegion,
                centerMapOnCurrentLocation: centerMapOnCurrentLocation,
                isMeasuring: isMeasuring,
                measurePoints: measurePoints,
                onMapTap: handleMapTap
            )
        }
    }

    var body: some View {
        NavigationStack {
            mapSurface
            // HeardNodeDirectory isn't observable; poll its revision so new
            // adverts appear without rebuilding the map on every packet.
            .task(id: activity.pollsHeardNodes(nodeSource)) {
                guard activity.pollsHeardNodes(nodeSource) else { return }
                var seenRevision = -1
                while !Task.isCancelled {
                    let directory = HeardNodeDirectory.shared
                    if directory.revision != seenRevision {
                        seenRevision = directory.revision
                        heardEntries = Array(directory.entries.values)
                    }
                    try? await Task.sleep(for: .seconds(15))
                }
            }
            .navigationTitle("Map")
            .connectionMenuToolbar()
            .keepsNavigationBarVisible()
            #if os(iOS)
            // See ChatsListView's identical fix — this NavigationStack sits
            // below the custom ConnectionStatusBar, so large-title mode
            // stacked a second block of vertical space under it.
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    MapOptionsMenu(
                        showRepeatersOnly: $showRepeatersOnly,
                        nodeSourceRaw: $nodeSourceRaw,
                        showsOwnLocation: showsOwnLocation,
                        setOwnLocationVisible: setOwnLocationVisible,
                        isSharingLocation: isSharingLocation,
                        toggleSharing: toggleSharing,
                        isRecordingTrack: isRecordingTrack,
                        setTrackRecording: setTrackRecording,
                        hasTrackPoints: hasTrackPoints,
                        showingTrackClearConfirmation: $showingTrackClearConfirmation,
                        isRecordingHeatmap: isRecordingHeatmap,
                        setHeatmapRecording: setHeatmapRecording,
                        showHeatmapOverlay: $showHeatmapOverlay,
                        showLiveTraffic: $showLiveTraffic,
                        fadeLiveTraffic: $fadeLiveTraffic,
                        hasHeatmapSamples: hasHeatmapSamples,
                        showingHeatmapClearConfirmation: $showingHeatmapClearConfirmation,
                        showingWaypointManager: $showingWaypointManager,
                        showingMeshCoreMapConsent: $showingMeshCoreMapConsent,
                        showingMeshWideConsent: $showingMeshWideConsent,
                        showingMeshWideSource: $showingMeshWideSource,
                        meshCoreMapFilter: meshCoreMapFilter,
                        isPrewarming: isPrewarming,
                        activeOverlay: activeOverlay,
                        prewarmVisibleArea: prewarmVisibleArea,
                        downloadVisibleArea: {
                            if let visibleRegion {
                                downloadRegion = DownloadRegion(region: visibleRegion)
                            } else {
                                ActionToastCenter.shared.show("Could not determine the visible area")
                            }
                        },
                        exportedWaypointsURL: $exportedWaypointsURL,
                        writeNodeWaypointsGPX: writeNodeWaypointsGPX,
                        showingMBTilesImporter: $showingMBTilesImporter,
                        offlinePacks: offlinePacks,
                        packDisplayName: packDisplayName,
                        setActivePack: setActivePack,
                        customTileSources: customTileSources,
                        showingAddCustomTileSource: $showingAddCustomTileSource,
                        setBasemap: setBasemap,
                        isMeasuring: isMeasuring,
                        setMeasuring: setMeasuring,
                        hasMeasurePoints: !measurePoints.isEmpty,
                        clearMeasurement: clearMeasurement
                    )
                }
            }
            // Wide screens (iPad, the unfolded iPhone Duo): the selected
            // node's details in a panel over the map's leading corner, so
            // the map stays visible and another pin can be tapped straight
            // away; a sheet everywhere else.
            .sheet(item: usesSidePanel ? .constant(nil) : $selectedContact) { contact in
                ContactMapDetailSheet(connection: connection, contact: contact, ownLocation: location.currentLocation)
            }
            .overlay(alignment: .topLeading) {
                if usesSidePanel, let contact = selectedContact {
                    ContactMapDetailSheet(connection: connection, contact: contact, ownLocation: location.currentLocation) {
                        selectedContact = nil
                    }
                    .id(contact.id)
                    // Up to 600 pt, less when the map is shorter (unfolded
                    // Duo). A fixed 420 pt cut the last row ("Analyze Line
                    // of Sight…") in half on iPad.
                    .frame(width: 340)
                    .frame(maxHeight: 600)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                    .padding(12)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: selectedContact?.id)
            .sheet(item: $downloadRegion) { item in
                OfflineRegionDownloadView(
                    region: item.region,
                    sources: OfflineTileSource.available(custom: customTileSources),
                    directory: Self.offlineMapsDirectory
                ) { url in
                    refreshOfflinePacks()
                    setActivePack(url)
                }
            }
            .sheet(isPresented: $showingWaypointManager) {
                MapWaypointManager(deviceProfileID: connection.profileID)
            }
            .fileImporter(isPresented: $showingMBTilesImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                handleImportResult(result)
            }
            .alert("Use the MeshCore Map for Paths?", isPresented: $showingMeshCoreMapConsent) {
                Button("Download") {
                    useMeshCoreMap = true
                    if let meshCoreMapFilter {
                        Task { await MeshCoreMapDirectory.shared.refresh(for: meshCoreMapFilter) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("SwiftMesh downloads the list of repeaters from the official MeshCore map (map.meshcore.io, about 20 MB) and keeps the ones near you on your radio settings. They're used only to place path hops that your contacts and heard nodes can't, shown dashed as estimates. Nothing is uploaded. Updates weekly.")
            }
            // Fetches or refilters when on and the stored list is missing,
            // a week old, or for somewhere else or other radio settings.
            .task(id: activity.displaying && !usingOfflinePack && useMeshCoreMap ? meshCoreMapFilter.map { "\(Int($0.latitude * 10)),\(Int($0.longitude * 10)),\($0.frequencyMHz),\($0.bandwidthKHz),\($0.spreadingFactor),\($0.radiusKm),\(useMeshCoreMap)" } : nil) {
                guard activity.displaying, !usingOfflinePack, useMeshCoreMap, !Task.isCancelled else { return }
                if let meshCoreMapFilter { MeshCoreMapDirectory.shared.refreshIfNeeded(for: meshCoreMapFilter) }
            }
            .alert("Show Mesh-Wide Traffic?", isPresented: $showingMeshWideConsent) {
                Button("Turn On") {
                    showMeshWideTraffic = true
                    showLiveTraffic = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("While the Map is open, SwiftMesh connects to the source in Mesh-Wide Traffic Source (by default Comchan's free public feed) and reads packets other observers heard, to draw their paths. Nothing is sent into the mesh. The feed sees your connection, its login and the regions you ask for; signing in as your node also shares your node's public key. See the privacy policy.")
            }
            // Reads other observers' packets only while the Map is open
            // with the option on (and a node to sign in with).
            // onDismiss, not only Done: the fields save as they're typed, so
            // a swipe-down must apply them (and reconnect) too.
            .sheet(isPresented: $showingMeshWideSource, onDismiss: {
                MeshWideTrafficService.shared.clear()
                meshWideSourceRevision += 1
            }) {
                MeshWideFeedSourceView()
            }
            .task(id: "\(activity.displaying)-\(usingOfflinePack)-\(showMeshWideTraffic)-\(showLiveTraffic)-\(meshWideSourceRevision)-\(connection.selfInfo?.publicKey.hexString ?? "")") {
                guard activity.displaying, !usingOfflinePack, !Task.isCancelled, showMeshWideTraffic, showLiveTraffic, let key = connection.selfInfo?.publicKey else { return }
                let nodeConfig = services.nodeConfig
                await MeshWideTrafficService.shared.run(publicKey: key, sign: { @MainActor data in await nodeConfig.sign(data) })
            }
            .alert("Import Failed", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .confirmationDialog("Clear Local Track?", isPresented: $showingTrackClearConfirmation, titleVisibility: .visible) {
                Button("Clear Track", role: .destructive) {
                    clearLocalTrack()
                }
            } message: {
                Text("This removes all \(trackPoints.count) saved location points for this device profile. This cannot be undone.")
            }
            .confirmationDialog("Clear Heatmap Data?", isPresented: $showingHeatmapClearConfirmation, titleVisibility: .visible) {
                Button("Clear Heatmap Data", role: .destructive) {
                    clearHeatmapData()
                }
            } message: {
                Text("This removes all \(heatmapSamples.count) recorded signal samples for this device profile. This cannot be undone.")
            }
            // The map's own use of location (its blue dot, the locate
            // button) ends when the map is off screen. It used to keep GPS
            // running for the rest of the session after one look at the
            // map. Recording a track or the signal heatmap still needs it.
            .onDisappear {
                mapVisible = false
                releaseDisplayLocation()
            }
            .onChange(of: scenePhase == .background) { _, background in
                guard mapVisible else { return }
                if background {
                    releaseDisplayLocation()
                } else {
                    updateLocationUpdates()
                }
            }
            .onAppear {
                mapVisible = true
                updateHeatmapCells()
                hasTrackPoints = !trackPoints.isEmpty
                hasHeatmapSamples = !heatmapSamples.isEmpty
                location.requestAuthorization()
                updateLocationUpdates()
                refreshOfflinePacks()
                syncCustomTileSources()
                loadActivePackIfNeeded()
            }
            .sheet(isPresented: $showingAddCustomTileSource, onDismiss: syncCustomTileSources) {
                AddCustomTileSourceView { source in
                    customTileSources = CustomTileSourceStore.shared.sources
                    if let source {
                        setBasemap(name: source.name, urlTemplate: source.urlTemplate)
                    }
                }
            }
            .background(
                LocationChangeObserver(location: location) {
                    recordTrackPointIfNeeded()
                    recenterMapIfNeeded()
                    shareLocationIfNeeded()
                }
            )
            .onChange(of: heatmapSamples.count) { _, _ in
                updateHeatmapCells()
                hasHeatmapSamples = !heatmapSamples.isEmpty
            }
            .onChange(of: trackPoints.count) { _, _ in
                hasTrackPoints = !trackPoints.isEmpty
            }
        }
    }

    private func markerIcon(_ contact: PersistedContact) -> String {
        switch contact.typeRawValue {
        case ContactType.repeater.rawValue: "antenna.radiowaves.left.and.right"
        case ContactType.room.rawValue: "person.3.fill"
        default: "person.fill"
        }
    }

    /// Best recorded SNR for this contact's messages; green ≥ 5 dB, orange ≥ 0, red below, gray unknown.
    /// Maintained incrementally on the contact itself by MessagingCenter
    /// as each message arrives — see PersistedContact.bestRecordedSNR.
    private func qualityColor(for contact: PersistedContact) -> Color {
        guard let best = contact.bestRecordedSNR else { return .gray }
        return heatmapColor(for: best)
    }

    /// Same thresholds as `qualityColor` above, applied to a heatmap cell's
    /// average SNR instead of a contact's best-ever SNR.
    private func heatmapColor(for averageSNR: Double) -> Color {
        if averageSNR >= 5 { return .green }
        if averageSNR >= 0 { return .orange }
        return .red
    }

    private func toggleSharing(_ on: Bool) {
        isSharingLocation = on
        // Same setting and same LocationManager reason as the Device tab's
        // "Update companion" toggle. With separate reasons, turning it on
        // there and off here left the Device tab's reason registered and
        // GPS running indefinitely.
        if on {
            location.requestAuthorization()
            location.startUpdating(reason: "companionGPS")
        } else {
            location.stopUpdating(reason: "companionGPS")
        }
        updateLocationUpdates()
        ActionToastCenter.shared.show(on ? "Sharing this phone's GPS with the node" : "Stopped sharing location")
        if on {
            shareLocationIfNeeded(force: true)
        }
    }

    /// Pushes the phone's fix to the node while sharing is on — throttled
    /// and de-duplicated against the Device tab through `CompanionGPSPusher`.
    private func shareLocationIfNeeded(force: Bool = false) {
        guard isSharingLocation, let coordinate = location.currentLocation else { return }
        let profileID = connection.profileID
        let nodeConfig = services.nodeConfig
        Task {
            let result = await CompanionGPSPusher.push(coordinate, profileID: profileID, using: nodeConfig, force: force)
            if force, result == false {
                ActionToastCenter.shared.show("Couldn't send location to the node — check the connection")
            }
        }
    }

    private func setOwnLocationVisible(_ visible: Bool) {
        showsOwnLocation = visible
        if visible {
            location.requestAuthorization()
        }
        updateLocationUpdates()
    }

    private func setTrackRecording(_ enabled: Bool) {
        isRecordingTrack = enabled
        if enabled {
            location.requestAuthorization()
        }
        updateLocationUpdates()
        if enabled {
            recordTrackPointIfNeeded()
        }
    }

    /// Recording itself happens in MessagingCenter (reachable regardless of
    /// which tab is open) reading this same @AppStorage key directly; this
    /// just keeps the phone's GPS turned on while the toggle is active, the
    /// same way `isRecordingTrack` does for the local-track feature.
    private func setHeatmapRecording(_ enabled: Bool) {
        isRecordingHeatmap = enabled
        if enabled {
            location.requestAuthorization()
        }
        updateLocationUpdates()
    }

    private func releaseDisplayLocation() {
        if !isRecordingTrack && !isRecordingHeatmap {
            location.stopUpdating(reason: "map")
        }
        needsRecentering = false
        location.stopUpdating(reason: "recenter")
    }

    private func updateLocationUpdates() {
        if isSharingLocation {
            location.startUpdating(reason: "companionGPS")
        }
        if activity.needsLocation(showOwn: showsOwnLocation, track: isRecordingTrack, heatmap: isRecordingHeatmap) {
            location.startUpdating(reason: "map")
        } else {
            location.stopUpdating(reason: "map")
        }
    }

    private func setMeasuring(_ enabled: Bool) {
        isMeasuring = enabled
        measurePoints = []
    }

    private func clearMeasurement() {
        measurePoints = []
    }

    /// A third tap starts a fresh measurement rather than doing nothing or
    /// erroring — the common "measure tool" convention (mesh-client's
    /// included) is that a new tap after a completed pair begins the next
    /// one, not that you have to explicitly clear first.
    private func handleMapTap(_ coordinate: CLLocationCoordinate2D) {
        if measurePoints.count >= 2 {
            measurePoints = [coordinate]
        } else {
            measurePoints.append(coordinate)
        }
    }

    private func centerMapOnCurrentLocation() {
        switch location.authorizationStatus {
        case .denied, .restricted:
            ActionToastCenter.shared.show(String(localized: "Location is off for SwiftMesh. Turn it on in Settings."))
            return
        case .notDetermined:
            location.requestAuthorization()
        default:
            break
        }
        // "recenter" keeps updates running until a fix arrives even with
        // Show My Location, tracks and heatmap all off (see
        // recenterMapIfNeeded, which stops it again).
        location.startUpdating(reason: "recenter")
        needsRecentering = true
        if location.currentLocation == nil {
            ActionToastCenter.shared.show(String(localized: "Finding your location…"))
        }
        recenterMapIfNeeded()
    }

    private func recenterMapIfNeeded() {
        guard needsRecentering, location.currentLocation != nil else { return }
        needsRecentering = false
        recenterRequest = UUID()
        location.stopUpdating(reason: "recenter")
    }

    private func recordTrackPointIfNeeded() {
        guard isRecordingTrack, let coordinate = location.currentLocation else { return }
        if let previous = trackPoints.last {
            let previousCoordinate = CLLocationCoordinate2D(latitude: previous.latitude, longitude: previous.longitude)
            guard GeoMath.distanceMeters(previousCoordinate, coordinate) >= 20 || Date.now.timeIntervalSince(previous.recordedAt) >= 120 else { return }
        }
        modelContext.insert(LocationTrackPoint(deviceProfileID: connection.profileID, latitude: coordinate.latitude, longitude: coordinate.longitude))
        try? modelContext.save()
    }

    private func clearLocalTrack() {
        for point in trackPoints {
            modelContext.delete(point)
        }
        try? modelContext.save()
        ActionToastCenter.shared.show("Track cleared")
    }

    private func clearHeatmapData() {
        for sample in heatmapSamples {
            modelContext.delete(sample)
        }
        try? modelContext.save()
        updateHeatmapCells()
        ActionToastCenter.shared.show("Heatmap data cleared")
    }

    private func prewarmVisibleArea() async {
        isPrewarming = true
        defer { isPrewarming = false }
        // MapKit persists tiles it has already rendered in its own on-disk
        // cache; forcing a snapshot of the current region nudges that cache
        // to warm up ahead of a trip somewhere with no connectivity. This
        // is not a guaranteed-available offline pack.
        guard let region = visibleRegion else {
            ActionToastCenter.shared.show("Could not determine the visible area")
            return
        }
        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = CGSize(width: 1, height: 1)
        let succeeded = (try? await MKMapSnapshotter(options: options).start()) != nil
        ActionToastCenter.shared.show(succeeded ? "Visible area cached for offline use" : "Caching failed — check your connection")
    }

    /// Exports saved mesh-contact and local planning coordinates, plus the
    /// opt-in phone GPS track when one exists. RX records themselves are not
    /// used to fabricate a track because they lack a phone capture location.
    private func writeNodeWaypointsGPX() -> URL? {
        let xml = nodeWaypointsGPX()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftMesh-Map-Data-\(UUID()).gpx")
        guard (try? xml.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    private func nodeWaypointsGPX() -> String {
        var points = visibleContacts.map { contact in
            let type = contact.typeRawValue == ContactType.repeater.rawValue ? "Repeater"
                : contact.typeRawValue == ContactType.room.rawValue ? "Room Server" : "Mesh Node"
            return GPXWaypoint(name: contact.advertisedName, type: type,
                               latitude: contact.latitude, longitude: contact.longitude)
        }
        points += waypoints.map { GPXWaypoint(name: $0.name, type: $0.waypointType,
                                               latitude: $0.latitude, longitude: $0.longitude) }
        let track = trackPoints.map { GPXTrackPoint(latitude: $0.latitude, longitude: $0.longitude, recordedAt: $0.recordedAt) }
        return GPXWriter.document(waypoints: points, track: track)
    }

    /// Where imported MBTiles packs live — Application Support so they
    /// survive app updates but aren't user-visible clutter in Documents/
    /// Files, matching how the rest of the app stores durable local state.
    private static var offlineMapsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OfflineMaps", isDirectory: true)
    }

    private func refreshOfflinePacks() {
        let directory = Self.offlineMapsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        offlinePacks = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }

    private func packDisplayName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    private func handleImportResult(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let source = urls.first else {
            if case let .failure(error) = result { importError = "Couldn't import: \(error.localizedDescription)" }
            return
        }
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }

        guard let reader = MBTilesReader(url: source) else {
            importError = "That file doesn't look like a valid MBTiles pack (no readable 'tiles' table)."
            return
        }
        _ = reader // validated it opens and parses before committing to a copy

        let directory = Self.offlineMapsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        if destination.pathExtension.isEmpty { destination.appendPathExtension("mbtiles") }
        do {
            try OfflinePack.install(from: source, to: destination)
        } catch {
            importError = "Couldn't save the imported map: \(error.localizedDescription)"
            return
        }
        refreshOfflinePacks()
        setActivePack(destination)
    }

    private func setActivePack(_ url: URL?) {
        guard let url else {
            activeOfflineMapPackPath = ""
            activeOverlay = nil
            return
        }
        guard let reader = MBTilesReader(url: url) else {
            importError = "Couldn't open this offline map."
            return
        }
        // An offline pack and a live basemap source both occupy the same
        // overlay slot — picking one clears the other rather than leaving
        // a stale preference that would silently win back on next launch.
        activeBasemapName = ""
        activeBasemapURLTemplate = ""
        activeOfflineMapPackPath = url.path
        activeOverlay = MBTilesOverlay(reader: reader)
    }

    /// Runs however the custom-source sheet closes (Done or swipe), so
    /// deleted sources leave the menu and a deleted active source stops
    /// rendering instead of being fetched on every launch.
    private func syncCustomTileSources() {
        customTileSources = CustomTileSourceStore.shared.sources
        guard !activeBasemapURLTemplate.isEmpty,
              activeBasemapURLTemplate != Basemap.usgsTopoURLTemplate,
              !customTileSources.contains(where: { $0.urlTemplate == activeBasemapURLTemplate })
        else { return }
        setBasemap(name: nil, urlTemplate: nil)
    }

    /// Mirrors `setActivePack`'s mutual exclusivity in the other direction.
    /// `name: nil` restores Apple's default map tiles.
    private func setBasemap(name: String?, urlTemplate: String?) {
        activeOfflineMapPackPath = ""
        guard let name, let urlTemplate else {
            activeBasemapName = ""
            activeBasemapURLTemplate = ""
            activeOverlay = nil
            return
        }
        activeBasemapName = name
        activeBasemapURLTemplate = urlTemplate
        activeOverlay = Basemap.tileOverlay(urlTemplate: urlTemplate)
    }

    private func loadActivePackIfNeeded() {
        guard activeOverlay == nil else { return }
        if prefersOfflineOnLaunch, !activeOfflineMapPackPath.isEmpty {
            guard let url = OfflinePack.restoredURL(path: activeOfflineMapPackPath, directory: Self.offlineMapsDirectory)
            else { return }
            setActivePack(url)
        } else if !activeBasemapURLTemplate.isEmpty {
            activeOverlay = Basemap.tileOverlay(urlTemplate: activeBasemapURLTemplate)
        }
    }
}

/// Isolates GPS-driven side effects (track recording, offline-map
/// recentering) so a location tick invalidates only this tiny view's body,
/// not MapTabView's. `LocationManager.currentLocation` is unthrottled (no
/// `distanceFilter` set) and fires on essentially every GPS update;
/// MapTabView.body used to read it directly inside its own `.onChange(of:)`
/// arguments, which — under Swift's Observation tracking — made the whole
/// body (and therefore the entire Map content tree: every marker, waypoint,
/// polyline, and heatmap circle) a dependent, rebuilding continuously
/// whenever location tracking was on.
private struct LocationChangeObserver: View {
    let location: LocationManager
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: location.currentLocation?.latitude) { _, _ in onChange() }
            .onChange(of: location.currentLocation?.longitude) { _, _ in onChange() }
    }
}

/// The map surface itself (MeshMapView + the recenter button), split out of
/// MapTabView for the same reason as MapOptionsMenu below: `LocationManager`
/// sets no `distanceFilter`, so `currentLocation` changes on essentially
/// every GPS callback while tracking is on — confirmed live as the actual
/// remaining cause of the options menu resetting its scroll every second or
/// two even after MapOptionsMenu was split out, since MapTabView.body was
/// still reading `location.currentLocation` and `connection.selfInfo`
/// directly (for `ownLocation:` and the initial-region calculation below),
/// which re-ran the whole body — including reconstructing the toolbar's
/// MapOptionsMenu — on every single GPS tick regardless. Both of those
/// reads now live here instead, so only this view (not MapTabView, and
/// not the sibling toolbar item) re-renders on a location change.
private struct MapContentView: View {
    let displaying: Bool
    let connection: DeviceConnection
    let overlay: MKTileOverlay?
    let contacts: [PersistedContact]
    let heardNodes: [HeardNodeDirectory.Entry]
    let waypoints: [MapWaypoint]
    let trackPoints: [LocationTrackPoint]
    let heatmapCells: [HeatmapGrid.Cell]
    let showHeatmapOverlay: Bool
    let showsOwnLocation: Bool
    let recenterRequest: UUID
    let markerIcon: (PersistedContact) -> String
    let markerColor: (PersistedContact) -> Color
    let heatmapColor: (Double) -> Color
    let routeSegments: [TraceRoute.Segment]
    let clearRoute: () -> Void
    /// Live traffic is computed here, not in MapTabView: it changes with
    /// every packet and every fade tick, and MapTabView's body also builds
    /// the toolbar, so re-running it reset the open Map Options menu each
    /// time (confirmed on device).
    let diagnostics: DiagnosticsService
    /// Every contact, located or not — `contacts` above is only the ones
    /// shown as markers, which may be repeaters only.
    let allContacts: [PersistedContact]
    @AppStorage("showLiveTrafficOverlay") private var showsLiveTraffic = false
    @AppStorage("fadeLiveTrafficLines") private var fadeLiveTraffic = true
    @AppStorage(MeshWideTrafficService.enabledKey) private var showsMeshWideTraffic = false
    private var meshWide: MeshWideTrafficService { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Refresh at the next arrival, fade step or history expiry.
    @State private var trafficClock = Date.now

    /// Set when lines don't fade, so they can be cleared by hand.
    private var clearTraffic: (() -> Void)? {
        guard !fadeLiveTraffic else { return nil }
        return {
            diagnostics.clearRecentTraffic()
            if showsMeshWideTraffic { meshWide.clearTraffic() }
        }
    }

    private func trafficOverlays() -> LiveTraffic.Display {
        var display = LiveTraffic.Display()
        guard displaying, showsLiveTraffic else { return display }
        let locate = trafficLocator()
        let now = max(trafficClock, .now)
        display.add(packets: diagnostics.mapTraffic, now: now, receiver: trafficReceiver,
                    fade: fadeLiveTraffic, reduceMotion: reduceMotion, locate: locate)
        for (observer, packets) in meshWidePacketsByObserver {
            display.add(packets: packets, now: now, receiver: observer, fade: fadeLiveTraffic,
                        reduceMotion: reduceMotion, observer: true, locate: locate)
        }
        display.flights.sort { $0.receivedAt < $1.receivedAt }
        return display
    }

    /// Other observers' packets grouped by where the observer is. Observers
    /// that can't be placed (not a contact, not heard, not on the MeshCore
    /// map) are left out: their paths would have no end.
    private var meshWidePacketsByObserver: [(TraceRoute.Point, [LiveTraffic.Packet])] {
        guard showsMeshWideTraffic, !meshWide.packets.isEmpty else { return [] }
        let index = RepeaterIndexCache.shared.index(for: allContacts)
        var grouped: [String: [LiveTraffic.Packet]] = [:]
        for packet in meshWide.packets {
            grouped[packet.observerKeyHex, default: []].append(packet.mapPacket)
        }
        return grouped.compactMap { key, packets in
            guard let node = index.node(keyHex: key), let lat = node.latitude, let lon = node.longitude else { return nil }
            return (TraceRoute.Point(latitude: lat, longitude: lon), packets)
        }
    }

    private var trafficReceiver: TraceRoute.Point? {
        connection.selfInfo.flatMap { info -> TraceRoute.Point? in
            info.latitude == 0 && info.longitude == 0 ? nil : TraceRoute.Point(latitude: info.latitude, longitude: info.longitude)
        }
    }

    /// Places a path hop at its located contact, remembering each lookup.
    private func trafficLocator() -> (Data) -> TraceRoute.Point? {
        let index = RepeaterIndexCache.shared.index(for: allContacts)
        var cache: [Data: TraceRoute.Point?] = [:]
        return { hash in
            if let cached = cache[hash] { return cached }
            let point = MapHopLocator.locate(hash, in: index, after: nil, allowEstimates: false)?.point
            cache[hash] = point
            return point
        }
    }
    @AppStorage(MapStyleOption.storageKey) private var mapStyleRaw = MapStyleOption.standard.rawValue
    @Binding var selectedContact: PersistedContact?
    @Binding var visibleRegion: MKCoordinateRegion?
    let centerMapOnCurrentLocation: () -> Void
    let isMeasuring: Bool
    let measurePoints: [CLLocationCoordinate2D]
    let onMapTap: (CLLocationCoordinate2D) -> Void

    private var location: LocationManager { LocationManager.shared }

    private var measuredDistance: String? {
        guard measurePoints.count == 2 else { return nil }
        return GeoMath.formattedDistance(GeoMath.distanceMeters(measurePoints[0], measurePoints[1]))
    }

    /// One-shot initial framing (see MeshMapView.hasSetInitialRegion).
    /// Recomputed on every body render since either input can arrive
    /// later than the first render; MeshMapView only actually applies
    /// whichever value is non-nil the first time, then never again this
    /// session.
    ///
    /// Used to prefer the connected node's own GPS outright, ignoring the
    /// phone's own location entirely whenever the node had ANY nonzero
    /// fix — confirmed live as the real reason the own-location marker
    /// never appeared without a manual zoom (twice reported, two
    /// different MapKit-internals fixes attempted first, both
    /// ineffective): per Apple's own docs, `MKMapView` doesn't create an
    /// annotation view at all for an annotation outside the visible
    /// region, so a repeater's GPS fix from a different physical location
    /// than the phone silently framed the marker off-screen — no rendering
    /// nudge could ever have fixed that, since the view genuinely didn't
    /// exist. Now frames a region that includes BOTH points whenever both
    /// are known, so the own-location marker is guaranteed to be inside
    /// the initial viewport regardless of how far it sits from the node.
    private var initialMapRegion: MKCoordinateRegion? {
        let nodeLocation: CLLocationCoordinate2D? = {
            guard let selfInfo = connection.selfInfo, selfInfo.latitude != 0 || selfInfo.longitude != 0 else { return nil }
            return CLLocationCoordinate2D(latitude: selfInfo.latitude, longitude: selfInfo.longitude)
        }()
        let phoneLocation = location.currentLocation

        let radiusMiles = 25.0
        let minimumSpanDegrees = (radiusMiles * 2 * 1_609.344) / 111_000  // ~meters per degree of latitude
        switch (nodeLocation, phoneLocation) {
        case (nil, nil):
            return nil
        case let (.some(only), nil), let (nil, .some(only)):
            let spanMeters = radiusMiles * 2 * 1_609.344
            return MKCoordinateRegion(center: only, latitudinalMeters: spanMeters, longitudinalMeters: spanMeters)
        case let (.some(node), .some(phone)):
            // Bounding box over both points, padded and floored to the
            // same 25-mile-radius minimum a single point would get — see
            // MeshMapView.Coordinator.zoomToFit for the identical pattern.
            let minLatitude = min(node.latitude, phone.latitude)
            let maxLatitude = max(node.latitude, phone.latitude)
            let minLongitude = min(node.longitude, phone.longitude)
            let maxLongitude = max(node.longitude, phone.longitude)
            let center = CLLocationCoordinate2D(
                latitude: (minLatitude + maxLatitude) / 2,
                longitude: (minLongitude + maxLongitude) / 2
            )
            let span = MKCoordinateSpan(
                latitudeDelta: max((maxLatitude - minLatitude) * 1.4, minimumSpanDegrees),
                longitudeDelta: max((maxLongitude - minLongitude) * 1.4, minimumSpanDegrees)
            )
            return MKCoordinateRegion(center: center, span: span)
        }
    }

    var body: some View {
        // Once per render: the legend used to recompute it as well.
        let traffic = trafficOverlays()
        return ZStack(alignment: .bottomTrailing) {
            MeshMapView(
                overlay: overlay,
                mapStyle: MapStyleOption(rawValue: mapStyleRaw) ?? .standard,
                contacts: contacts,
                heardNodes: heardNodes,
                waypoints: waypoints,
                trackPoints: trackPoints,
                heatmapCells: showHeatmapOverlay ? heatmapCells : [],
                routeSegments: routeSegments,
                trafficSegments: traffic.segments,
                trafficFlights: traffic.flights,
                ownLocation: displaying && showsOwnLocation ? location.currentLocation : nil,
                recenterRequest: recenterRequest,
                recenterLocation: location.currentLocation,
                markerIcon: markerIcon,
                markerColor: markerColor,
                heatmapColor: heatmapColor,
                selectedContact: $selectedContact,
                visibleRegion: $visibleRegion,
                initialRegion: initialMapRegion,
                isMeasuring: isMeasuring,
                measurePoints: measurePoints,
                onMapTap: onMapTap
            )

            if isMeasuring {
                VStack {
                    Text(measuredDistance.map { "Distance: \($0)" } ?? "Tap two points to measure")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                        .padding(.top, 12)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
            }

            Button(action: centerMapOnCurrentLocation) {
                Image(systemName: "location.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 44, height: 44)
                    .glassBackground(in: Circle(), interactive: true)
            }
            .accessibilityLabel("Center map on my location")
            .padding(16)
        }
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 8) {
                if !routeSegments.isEmpty {
                    routeLegend
                }
                if showsLiveTraffic {
                    trafficLegend(isEmpty: traffic.segments.isEmpty && traffic.flights.isEmpty)
                }
            }
            .padding(12)
        }
        .task(id: traffic.nextRefresh) {
            guard let deadline = traffic.nextRefresh else { return }
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            trafficClock = .now
        }
    }

    private func trafficLegend(isEmpty: Bool) -> some View {
        HStack(spacing: 10) {
            Text("Live traffic").font(.caption.bold())
            ForEach(LiveTraffic.Kind.allCases, id: \.self) { kind in
                HStack(spacing: 3) {
                    Capsule().fill(kind.color).frame(width: 14, height: 4)
                    Text(kind.title).font(.caption2)
                }
            }
            // Live counts belong here, on the map: in Map Options they
            // rebuilt the open menu every second and scrolled it to the top.
            if showsMeshWideTraffic, meshWide.status == .receiving {
                Text("Mesh-wide: \(meshWide.packets.count) packets, \(meshWide.observerCount) observers")
                    .font(.caption2).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if isEmpty {
                Text("Listening…").font(.caption2).foregroundStyle(.secondary)
            } else if let clearTraffic {
                Button("Clear", action: clearTraffic)
                    .font(.caption.bold())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassBackground(in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live traffic shown: blue messages, purple adverts, orange other packets")
        .accessibilityActions {
            if let clearTraffic {
                Button("Clear traffic", action: clearTraffic)
            }
        }
    }

    private var routeLegend: some View {
        HStack(spacing: 10) {
            Text("Traced route").font(.caption.bold())
            ForEach([("≥ 5 dB", 5.0), ("−5 to 5", 0.0), ("< −5", -10.0)], id: \.0) { label, snr in
                HStack(spacing: 3) {
                    Capsule().fill(TraceRoute.color(forSNR: snr)).frame(width: 14, height: 4)
                    Text(label).font(.caption2)
                }
            }
            Button("Clear", action: clearRoute)
                .font(.caption.bold())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassBackground(in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Traced route shown, coloured by signal: green strong, yellow workable, red marginal")
        .accessibilityAction(named: "Clear route", clearRoute)
    }
}

/// The map's toolbar options menu, split out of MapTabView so it isn't
/// reconstructed every time MapTabView's own @Query properties (contacts,
/// live mesh traffic constantly updates those) change. A Menu's presented
/// content resets its scroll position whenever the view hosting it
/// re-renders, even if the rendered content ends up identical — confirmed
/// live: contacts updating from ordinary mesh traffic, or a heatmap/track
/// sample landing while recording, was enough to kick the menu back to the
/// top every second or two while it was open. This view only takes plain
/// values, Bindings to MapTabView's own @State, and rarely-changing
/// booleans (hasTrackPoints/hasHeatmapSamples, kept in sync by MapTabView
/// only on an actual empty<->non-empty transition) — none of which churn
/// from contacts or from every individual recorded sample/point, so it
/// stays untouched while those update elsewhere in MapTabView.
private struct MapOptionsMenu: View {
    @Binding var showRepeatersOnly: Bool
    @Binding var nodeSourceRaw: String
    let showsOwnLocation: Bool
    let setOwnLocationVisible: (Bool) -> Void
    let isSharingLocation: Bool
    let toggleSharing: (Bool) -> Void
    let isRecordingTrack: Bool
    let setTrackRecording: (Bool) -> Void
    let hasTrackPoints: Bool
    @Binding var showingTrackClearConfirmation: Bool
    let isRecordingHeatmap: Bool
    let setHeatmapRecording: (Bool) -> Void
    @Binding var showHeatmapOverlay: Bool
    @Binding var showLiveTraffic: Bool
    @Binding var fadeLiveTraffic: Bool
    let hasHeatmapSamples: Bool
    @Binding var showingHeatmapClearConfirmation: Bool
    @Binding var showingWaypointManager: Bool
    @Binding var showingMeshCoreMapConsent: Bool
    @Binding var showingMeshWideConsent: Bool
    @Binding var showingMeshWideSource: Bool
    @AppStorage(MeshWideTrafficService.enabledKey) private var showMeshWideTraffic = false
    private var meshWide: MeshWideTrafficService { .shared }
    let meshCoreMapFilter: MeshCoreMapDirectory.Filter?
    @AppStorage(MeshCoreMapDirectory.enabledKey) private var useMeshCoreMap = false
    private var meshCoreMap: MeshCoreMapDirectory { .shared }
    let isPrewarming: Bool
    let activeOverlay: MKTileOverlay?
    let prewarmVisibleArea: () async -> Void
    let downloadVisibleArea: () -> Void
    @Binding var exportedWaypointsURL: URL?
    let writeNodeWaypointsGPX: () -> URL?
    @Binding var showingMBTilesImporter: Bool
    let offlinePacks: [URL]
    let packDisplayName: (URL) -> String
    let setActivePack: (URL?) -> Void
    @AppStorage(MapStyleOption.storageKey) private var mapStyleRaw = MapStyleOption.standard.rawValue
    let customTileSources: [CustomTileSource]
    @Binding var showingAddCustomTileSource: Bool
    let setBasemap: (String?, String?) -> Void
    let isMeasuring: Bool
    let setMeasuring: (Bool) -> Void
    let hasMeasurePoints: Bool
    let clearMeasurement: () -> Void

    /// What Show Mesh-Wide Traffic is doing, for the menu.
    private var meshWideStatus: String {
        switch meshWide.status {
        case .idle: String(localized: "Waiting for a connected node")
        case .connecting: String(localized: "Connecting to the broker…")
        // No live counts here (they're in the map's traffic legend): any
        // value that changes while the menu is open rebuilds it and
        // scrolls it back to the top.
        case .receiving: useMeshCoreMap
            ? String(localized: "Receiving mesh-wide traffic")
            : String(localized: "Receiving · turn on Use MeshCore Map for Paths to place observers")
        case .refused: String(localized: "This source doesn't allow reading with this login")
        case .needsRegion: String(localized: "Set your region (IATA code) in Settings › MeshCore MQTT Network")
        case .needsBrokerSettings: MeshWideFeedSettings.source == .custom
            ? String(localized: "Enter a broker in Mesh-Wide Traffic Source")
            : String(localized: "Set up MeshCore MQTT Network in Settings")
        case let .failed(reason): String(localized: "Couldn't connect: \(reason)")
        }
    }

    /// "42 repeaters nearby · updated 3 days ago", or why there are none.
    private var meshCoreMapStatus: String {
        if meshCoreMapFilter == nil { return String(localized: "Connect a radio to download") }
        if meshCoreMap.lastFailed && meshCoreMap.updatedAt == nil { return String(localized: "Couldn't reach the MeshCore map") }
        guard let updatedAt = meshCoreMap.updatedAt else { return String(localized: "Not downloaded yet") }
        let age = updatedAt.formatted(.relative(presentation: .named))
        return String(localized: "\(meshCoreMap.entries.count) repeaters nearby · updated \(age)")
    }

    var body: some View {
        Menu {
            Picker("Map Style", selection: $mapStyleRaw) {
                ForEach(MapStyleOption.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            }
            .pickerStyle(.menu)
            Picker("Nodes on Map", selection: $nodeSourceRaw) {
                ForEach(MapNodeSource.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.menu)
            Toggle("Repeaters & Rooms Only", isOn: $showRepeatersOnly)
            Toggle("Show My Location", isOn: Binding(
                get: { showsOwnLocation },
                set: { setOwnLocationVisible($0) }
            ))
            Toggle("Share My Location", isOn: Binding(
                get: { isSharingLocation },
                set: { toggleSharing($0) }
            ))
            Toggle("Record Local Track", isOn: Binding(
                get: { isRecordingTrack },
                set: { setTrackRecording($0) }
            ))
            if hasTrackPoints {
                Button("Clear Local Track", role: .destructive) {
                    showingTrackClearConfirmation = true
                }
            }
            Divider()
            Toggle("Record Signal Heatmap", isOn: Binding(
                get: { isRecordingHeatmap },
                set: { setHeatmapRecording($0) }
            ))
            Toggle("Show Signal Heatmap", isOn: $showHeatmapOverlay)
            Toggle("Show Live Traffic", isOn: $showLiveTraffic)
            if showLiveTraffic {
                Toggle("Fade Traffic Lines", isOn: $fadeLiveTraffic)
            }
            Toggle("Show Mesh-Wide Traffic", isOn: Binding(
                get: { showMeshWideTraffic && showLiveTraffic },
                set: { on in
                    if on {
                        showingMeshWideConsent = true
                    } else {
                        showMeshWideTraffic = false
                        meshWide.clear()
                    }
                }
            ))
            if showMeshWideTraffic && showLiveTraffic {
                Text(meshWideStatus)
            }
            Button("Mesh-Wide Traffic Source…", systemImage: "antenna.radiowaves.left.and.right.circle") {
                showingMeshWideSource = true
            }
            if hasHeatmapSamples {
                Button("Clear Heatmap Data", role: .destructive) {
                    showingHeatmapClearConfirmation = true
                }
            }
            Divider()
            Toggle("Use MeshCore Map for Paths", isOn: Binding(
                get: { useMeshCoreMap },
                set: { on in
                    if on {
                        showingMeshCoreMapConsent = true
                    } else {
                        useMeshCoreMap = false
                        meshCoreMap.clear()
                    }
                }
            ))
            if useMeshCoreMap {
                Button(meshCoreMap.isUpdating ? "Updating MeshCore Map…" : "Update MeshCore Map Data", systemImage: "arrow.clockwise") {
                    if let meshCoreMapFilter {
                        Task { await meshCoreMap.refresh(for: meshCoreMapFilter) }
                    }
                }
                .disabled(meshCoreMap.isUpdating || meshCoreMapFilter == nil)
                Text(meshCoreMapStatus)
            }
            Divider()
            Toggle("Measure Distance", isOn: Binding(
                get: { isMeasuring },
                set: { setMeasuring($0) }
            ))
            if hasMeasurePoints {
                Button("Clear Measurement") {
                    clearMeasurement()
                }
            }
            Button("Manage Local Waypoints", systemImage: "mappin.and.ellipse") {
                showingWaypointManager = true
            }
            Button(isPrewarming ? "Caching…" : "Pre-cache Visible Area", systemImage: "arrow.down.circle") {
                Task { await prewarmVisibleArea() }
            }
            .disabled(isPrewarming || activeOverlay != nil)
            Button("Download Area for Offline Use…", systemImage: "square.and.arrow.down.on.square") {
                downloadVisibleArea()
            }
            Button("Prepare GPX Map Data", systemImage: "square.and.arrow.up") {
                exportedWaypointsURL = writeNodeWaypointsGPX()
                ActionToastCenter.shared.show(exportedWaypointsURL != nil ? "GPX ready — tap Share" : "No map data to export")
            }
            if let exportedWaypointsURL {
                ShareLink(item: exportedWaypointsURL, preview: SharePreview("SwiftMesh Map Data")) {
                    Label("Share GPX Map Data", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
            }
            Divider()
            Menu("Basemap") {
                Button("Apple Maps (Default)") { setBasemap(nil, nil) }
                Button("USGS Topo (US)") { setBasemap("USGS Topo", Basemap.usgsTopoURLTemplate) }
                ForEach(customTileSources) { source in
                    Button(source.name) { setBasemap(source.name, source.urlTemplate) }
                }
                Divider()
                Button("Add Custom Tile Source…", systemImage: "plus") {
                    showingAddCustomTileSource = true
                }
            }
            Divider()
            Button("Import Offline Map (MBTiles)…", systemImage: "square.and.arrow.down") {
                showingMBTilesImporter = true
            }
            if let offline = activeOverlay as? MBTilesOverlay {
                Text("Offline tiles · \(offline.reader.url.lastPathComponent)")
                Text("Automatic map directory and traffic feed updates paused")
            }
            if !offlinePacks.isEmpty {
                Menu("Offline Maps") {
                    Button("None (Live Map)") { setActivePack(nil) }
                    ForEach(offlinePacks, id: \.self) { pack in
                        Button(packDisplayName(pack)) { setActivePack(pack) }
                    }
                }
            }
        } label: {
            Label("Map Options", systemImage: "slider.horizontal.3")
        }
    }
}

private extension PersistedContact {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

private extension MapWaypoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// Places a path hop on the map. A full 32-byte key (an advert's sender) is
/// that node; a short hop prefix is the one located repeater or room
/// matching it among contacts and nodes heard advertising. Lines are only
/// drawn where that's unambiguous — the map doesn't guess, unlike the
/// "Name?" labels under messages. With the MeshCore map on
/// (`allowEstimates`), a hop it can't pin down is placed at the candidate
/// nearest the previous hop, within `maximumEstimateKm`, and marked as an
/// estimate so it's drawn dashed.
enum MapHopLocator {
    /// Further than a plausible LoRa hop; a nearer candidate is missing.
    static let maximumEstimateKm: Double = 150

    static func locate(
        _ hash: Data,
        in index: RepeaterResolver.Index,
        after previous: TraceRoute.Point?,
        allowEstimates: Bool
    ) -> TraceRoute.Located? {
        let candidates: [RepeaterResolver.Candidate]
        if hash.count == 32 {
            candidates = index.node(keyHex: hash.hexString).map { [$0] } ?? []
        } else {
            candidates = index.relays(matching: hash.hexString).filter(\.hasPosition)
        }
        if candidates.count == 1, let lat = candidates[0].latitude, let lon = candidates[0].longitude,
           !candidates[0].fromMap || allowEstimates {
            return TraceRoute.Located(point: TraceRoute.Point(latitude: lat, longitude: lon), isEstimated: candidates[0].fromMap)
        }
        guard allowEstimates, candidates.count > 1, let previous else { return nil }
        let nearest = candidates.compactMap { candidate -> (TraceRoute.Point, Double)? in
            guard let lat = candidate.latitude, let lon = candidate.longitude else { return nil }
            let km = MeshCoreMapDirectory.distanceKm(previous.latitude, previous.longitude, lat, lon)
            return (TraceRoute.Point(latitude: lat, longitude: lon), km)
        }.min { $0.1 < $1.1 }
        guard let nearest, nearest.1 <= maximumEstimateKm else { return nil }
        return TraceRoute.Located(point: nearest.0, isEstimated: true)
    }
}

/// Identifiable wrapper so the visible region can drive `.sheet(item:)`.
struct DownloadRegion: Identifiable {
    let id = UUID()
    let region: MKCoordinateRegion
}

/// Map Options > Nodes on Map. Contacts are the companion's own contact
/// table; heard nodes are everything this phone has heard advertise with a
/// position (HeardNodeDirectory), which with auto-add off is most of the mesh.
enum MapNodeSource: String, CaseIterable, Identifiable {
    case all, contacts, heard

    static let storageKey = "mapNodeSource"
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .all: "All Nodes"
        case .contacts: "Contacts Only"
        case .heard: "Heard Nodes Only"
        }
    }
}
