//
//  MeshMapView.swift
//  SwiftMesh
//
//  MKMapView wrapped for SwiftUI — the map's ONLY rendering path (both live
//  and offline). SwiftUI's native `Map`/`Marker` has no annotation
//  clustering API at all (confirmed against the MapKit SDK interface
//  directly: `clusteringIdentifier` only exists on the older
//  `MKAnnotationView`), so a mesh with hundreds of nearby repeaters — real,
//  confirmed live at 1,035 markers on one profile — forced SwiftUI's Map to
//  composite every single annotation on every interaction, stalling Core
//  Animation's layer commit for multiple seconds. MKMapView's clustering
//  collapses overlapping markers into a single "+N" badge until zoomed in,
//  which is the actual fix; there is no Swift-side workaround for a
//  capability the declarative Map simply doesn't expose.
//
//  `overlay` is optional: non-nil renders an imported MBTiles pack (the
//  original offline-only use of this view); nil leaves MKMapView showing
//  its own default Apple Maps tiles, which is now the "live" mode too.
//

import SwiftUI
import MapKit
import MeshCore

/// MapKit has no built-in "does this region contain this point" check —
/// confirmed via DocumentationSearch, MKCoordinateRegion only exposes
/// `center`/`span`. Used to guarantee the own-location marker is inside
/// the viewport the moment it's added, regardless of how the current
/// region was set or by what timing — see that call site's own comment
/// for why an earlier, timing-dependent fix wasn't enough.
private extension MKCoordinateRegion {
    func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        abs(coordinate.latitude - center.latitude) <= span.latitudeDelta / 2
            && abs(coordinate.longitude - center.longitude) <= span.longitudeDelta / 2
    }

    /// The smallest region containing both this region's current bounds
    /// and the given coordinate, padded generously (same multiplier
    /// `MeshMapView.Coordinator.zoomToFit` uses for an analogous
    /// bounding-box problem) so the point doesn't land right at the edge.
    func including(_ coordinate: CLLocationCoordinate2D) -> MKCoordinateRegion {
        let minLatitude = min(center.latitude - span.latitudeDelta / 2, coordinate.latitude)
        let maxLatitude = max(center.latitude + span.latitudeDelta / 2, coordinate.latitude)
        let minLongitude = min(center.longitude - span.longitudeDelta / 2, coordinate.longitude)
        let maxLongitude = max(center.longitude + span.longitudeDelta / 2, coordinate.longitude)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLatitude + maxLatitude) / 2, longitude: (minLongitude + maxLongitude) / 2),
            span: MKCoordinateSpan(latitudeDelta: (maxLatitude - minLatitude) * 1.4, longitudeDelta: (maxLongitude - minLongitude) * 1.4)
        )
    }
}

#if os(iOS)
import UIKit
typealias PlatformViewRepresentable = UIViewRepresentable
#elseif os(macOS)
import AppKit
typealias PlatformViewRepresentable = NSViewRepresentable
#endif

/// The base map style (Map Options > Map Style). An imported offline pack is
/// drawn above whichever style is chosen.
enum MapStyleOption: String, CaseIterable, Identifiable {
    case standard
    case satellite
    case hybrid

    static let storageKey = "mapStyle"

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .standard: "Standard"
        case .satellite: "Satellite"
        case .hybrid: "Hybrid"
        }
    }

    var configuration: MKMapConfiguration {
        switch self {
        case .standard: MKStandardMapConfiguration(elevationStyle: .realistic)
        case .satellite: MKImageryMapConfiguration(elevationStyle: .realistic)
        case .hybrid: MKHybridMapConfiguration(elevationStyle: .realistic)
        }
    }
}

struct MeshMapView: PlatformViewRepresentable {
    let overlay: MKTileOverlay?
    var mapStyle: MapStyleOption = .standard
    let contacts: [PersistedContact]
    /// Nodes heard advertising (HeardNodeDirectory) that aren't contacts —
    /// most repeaters, when the companion's auto-add is off. Plotted as
    /// plain gray markers; they have no contact page to open.
    var heardNodes: [HeardNodeDirectory.Entry] = []
    let waypoints: [MapWaypoint]
    let trackPoints: [LocationTrackPoint]
    let heatmapCells: [HeatmapGrid.Cell]
    /// The last path trace, one segment per hop (see TraceRoute).
    var routeSegments: [TraceRoute.Segment] = []
    var trafficSegments: [LiveTraffic.Segment] = []
    /// Recent packets' journeys, each animated once as a moving dot.
    var trafficFlights: [LiveTraffic.Flight] = []
    let ownLocation: CLLocationCoordinate2D?
    let recenterRequest: UUID
    /// Where the locate button centres: this device's position, whether or
    /// not its marker is shown (`ownLocation` is nil with Show My Location
    /// off, which left the button doing nothing).
    var recenterLocation: CLLocationCoordinate2D? = nil
    let markerIcon: (PersistedContact) -> String
    let markerColor: (PersistedContact) -> Color
    let heatmapColor: (Double) -> Color
    @Binding var selectedContact: PersistedContact?
    /// Reported back up on every camera move so `MapTabView` can prewarm
    /// MapKit's own tile cache for the currently visible area — the one
    /// piece of state SwiftUI's `Map` used to hand over for free via
    /// `MapCameraPosition` and a plain `MKMapView` has to report explicitly.
    @Binding var visibleRegion: MKCoordinateRegion?
    /// Applied exactly once (tracked on the coordinator, not re-applied on
    /// every recompute) when there's no offline pack dictating its own
    /// bounding region — MapTabView recomputes this every body render as
    /// its inputs (node GPS, phone GPS) become available, so it may start
    /// nil and arrive later once location permission resolves.
    let initialRegion: MKCoordinateRegion?
    /// Distance-measure tool (Map Options > Measure Distance). While on, a
    /// map tap is captured by `onMapTap` instead of the normal annotation-
    /// selection flow; MapTabView owns the actual point list and mode.
    let isMeasuring: Bool
    let measurePoints: [CLLocationCoordinate2D]
    let onMapTap: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func makeMapView(coordinator: Coordinator) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = coordinator
        mapView.showsCompass = true
        mapView.showsScale = true
        #if os(iOS)
        let tapGesture = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleMapTap(_:)))
        mapView.addGestureRecognizer(tapGesture)
        #elseif os(macOS)
        let tapGesture = NSClickGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleMapTap(_:)))
        mapView.addGestureRecognizer(tapGesture)
        #endif
        if let overlay {
            mapView.addOverlay(overlay, level: .aboveLabels)
            // Only an offline MBTiles pack has a bounded region to jump to;
            // a basemap tile source (USGS Topo, a custom XYZ source) covers
            // the whole world, so the map just stays wherever it already is.
            if let region = (overlay as? MBTilesOverlay)?.reader.boundingRegion {
                mapView.setRegion(region, animated: false)
            }
        }
        coordinator.appliedOverlay = overlay
        return mapView
    }

    func updateMapView(_ mapView: MKMapView, coordinator: Coordinator) {
        // Keep the delegate's copy of this struct fresh so selection
        // callbacks and marker styling closures see current values.
        coordinator.parent = self

        if coordinator.appliedMapStyle != mapStyle {
            mapView.preferredConfiguration = mapStyle.configuration
            coordinator.appliedMapStyle = mapStyle
        }

        // makeMapView only runs once — SwiftUI reuses this same MKMapView
        // across re-renders, so importing, selecting, restoring, or
        // disabling an offline pack after the map is already on screen
        // must be applied here too, or it silently has no visible effect.
        if coordinator.appliedOverlay !== overlay {
            if let old = coordinator.appliedOverlay {
                mapView.removeOverlay(old)
            }
            if let overlay {
                mapView.addOverlay(overlay, level: .aboveLabels)
                if let region = (overlay as? MBTilesOverlay)?.reader.boundingRegion {
                    mapView.setRegion(region, animated: false)
                }
            }
            coordinator.appliedOverlay = overlay
        }

        // Compare every displayed value. A sync can replace an interior
        // contact without changing the count or latest modification date.
        let contactsKey = contacts.map {
            ContactPin(id: $0.id, latitude: $0.latitude, longitude: $0.longitude,
                       icon: markerIcon($0), color: markerColor($0), name: $0.advertisedName)
        }
        if contactsKey != coordinator.appliedContactsKey {
            coordinator.appliedContactsKey = contactsKey
            // Diffed by more than just ID: an unchanged contact ID whose
            // position, icon, or color changed since it was added is removed
            // and re-added rather than left in place — see ContactAnnotation's
            // `signature` doc comment for why an in-place update doesn't work.
            let existing = mapView.annotations.compactMap { $0 as? ContactAnnotation }
            let existingByID = Dictionary(existing.map { ($0.contactID, $0) }, uniquingKeysWith: { first, _ in first })
            let currentIDs = Set(contacts.map(\.id))
            mapView.removeAnnotations(existing.filter { !currentIDs.contains($0.contactID) })
            var toAdd: [ContactAnnotation] = []
            var seen = Set<String>()
            for (contact, signature) in zip(contacts, contactsKey) where seen.insert(contact.id).inserted {
                if let current = existingByID[contact.id] {
                    if current.signature != signature {
                        mapView.removeAnnotation(current)
                        toAdd.append(ContactAnnotation(contact: contact, signature: signature))
                    }
                } else {
                    toAdd.append(ContactAnnotation(contact: contact, signature: signature))
                }
            }
            if !toAdd.isEmpty {
                mapView.addAnnotations(toAdd)
            }

        }

        if heardNodes != coordinator.appliedHeardNodes {
            coordinator.appliedHeardNodes = heardNodes
            // Heard-only nodes: same remove/re-add-on-change approach.
            let existingHeard = mapView.annotations.compactMap { $0 as? HeardNodeAnnotation }
            let existingHeardByKey = Dictionary(existingHeard.map { ($0.keyHex, $0) }, uniquingKeysWith: { first, _ in first })
            let currentHeardKeys = Set(heardNodes.filter { $0.latitude != nil && $0.longitude != nil }.map(\.publicKeyHex))
            mapView.removeAnnotations(existingHeard.filter { !currentHeardKeys.contains($0.keyHex) })
            var heardToAdd: [HeardNodeAnnotation] = []
            for node in heardNodes {
                // Signature first: building the annotation formats a relative
                // date and localizes a string, so only do that when it's needed.
                guard let signature = HeardNodeAnnotation.signature(for: node) else { continue }
                if let current = existingHeardByKey[node.publicKeyHex] {
                    if current.signature != signature, let annotation = HeardNodeAnnotation(node) {
                        mapView.removeAnnotation(current)
                        heardToAdd.append(annotation)
                    }
                } else if let annotation = HeardNodeAnnotation(node) {
                    heardToAdd.append(annotation)
                }
            }
            if !heardToAdd.isEmpty {
                mapView.addAnnotations(heardToAdd)
            }
        }

        // Same staleness issue as ContactAnnotation above, same fix: a
        // waypoint whose ID persists but whose position/name/type changed
        // used to be left in place unchanged, since ID membership alone
        // was the only thing ever compared here.
        let existingWaypoints = mapView.annotations.compactMap { $0 as? WaypointAnnotation }
        let existingWaypointsByID = Dictionary(uniqueKeysWithValues: existingWaypoints.map { ($0.waypointID, $0) })
        let currentWaypointIDs = Set(waypoints.map(\.id))
        mapView.removeAnnotations(existingWaypoints.filter { !currentWaypointIDs.contains($0.waypointID) })
        var waypointsToAdd: [WaypointAnnotation] = []
        for waypoint in waypoints {
            let signature = "\(waypoint.latitude),\(waypoint.longitude)|\(waypoint.name)|\(waypoint.waypointType)"
            if let current = existingWaypointsByID[waypoint.id] {
                if current.signature != signature {
                    mapView.removeAnnotation(current)
                    waypointsToAdd.append(WaypointAnnotation(waypoint: waypoint, signature: signature))
                }
            } else {
                waypointsToAdd.append(WaypointAnnotation(waypoint: waypoint, signature: signature))
            }
        }
        if !waypointsToAdd.isEmpty {
            mapView.addAnnotations(waypointsToAdd)
        }

        // The tile overlay (if any) remains in place while the local track
        // is refreshed. The track is a local device record, so it's
        // rendered independently of any imported map pack and never sent
        // to the mesh.
        // Track and measure lines are rebuilt only when their points
        // change. This update runs on every SwiftUI re-render (each GPS
        // tick and region change included), and rebuilding a long track
        // polyline each time was wasted work. MeasureOverlay and the route
        // and traffic overlays subclass MKPolyline, so they're excluded
        // from the track set explicitly.
        let trackSignature = trackPoints.count > 1
            ? "\(trackPoints.count):\(trackPoints.first?.latitude ?? 0),\(trackPoints.first?.longitude ?? 0):\(trackPoints.last?.latitude ?? 0),\(trackPoints.last?.longitude ?? 0)"
            : ""
        if coordinator.appliedTrackSignature != trackSignature {
            let existingTracks = mapView.overlays.compactMap { $0 as? MKPolyline }.filter { !($0 is MeasureOverlay) && !($0 is RouteSegmentOverlay) && !($0 is TrafficSegmentOverlay) }
            mapView.removeOverlays(existingTracks)
            if trackPoints.count > 1 {
                var coordinates = trackPoints.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
                let track = MKPolyline(coordinates: &coordinates, count: coordinates.count)
                mapView.addOverlay(track, level: .aboveLabels)
            }
            coordinator.appliedTrackSignature = trackSignature
        }

        let measureSignature = measurePoints.count == 2
            ? measurePoints.map { "\($0.latitude),\($0.longitude)" }.joined(separator: ";")
            : ""
        if coordinator.appliedMeasureSignature != measureSignature {
            let existingMeasureLines = mapView.overlays.compactMap { $0 as? MeasureOverlay }
            mapView.removeOverlays(existingMeasureLines)
            if measurePoints.count == 2 {
                var coordinates = measurePoints
                let line = MeasureOverlay(coordinates: &coordinates, count: coordinates.count)
                mapView.addOverlay(line, level: .aboveLabels)
            }
            coordinator.appliedMeasureSignature = measureSignature
        }

        // Route segments change only when a new trace completes, so like the
        // heatmap below they're rebuilt only when they actually changed.
        if coordinator.appliedRouteSegments != routeSegments {
            mapView.removeOverlays(mapView.overlays.compactMap { $0 as? RouteSegmentOverlay })
            for segment in routeSegments {
                var coordinates = [
                    CLLocationCoordinate2D(latitude: segment.start.latitude, longitude: segment.start.longitude),
                    CLLocationCoordinate2D(latitude: segment.end.latitude, longitude: segment.end.longitude),
                ]
                let overlay = RouteSegmentOverlay(coordinates: &coordinates, count: coordinates.count)
                overlay.strokeColor = PlatformColor(TraceRoute.color(forSNR: segment.snr))
                overlay.isEstimated = segment.isEstimated
                mapView.addOverlay(overlay, level: .aboveLabels)
            }
            coordinator.appliedRouteSegments = routeSegments
        }

        // Live traffic changes as packets arrive and fade, and stays small
        // (one segment per distinct hop), so it's rebuilt on change too.
        if coordinator.appliedTrafficSegments != trafficSegments {
            mapView.removeOverlays(mapView.overlays.compactMap { $0 as? TrafficSegmentOverlay })
            for segment in trafficSegments {
                var coordinates = [
                    CLLocationCoordinate2D(latitude: segment.start.latitude, longitude: segment.start.longitude),
                    CLLocationCoordinate2D(latitude: segment.end.latitude, longitude: segment.end.longitude),
                ]
                let overlay = TrafficSegmentOverlay(coordinates: &coordinates, count: coordinates.count)
                overlay.strokeColor = PlatformColor(segment.kind.color.opacity(segment.opacity))
                mapView.addOverlay(overlay, level: .aboveLabels)
            }
            coordinator.appliedTrafficSegments = trafficSegments
        }
        if coordinator.appliedTrafficFlights != trafficFlights {
            let animator = coordinator.packetAnimator ?? TrafficPacketAnimator(mapView: mapView)
            coordinator.packetAnimator = animator
            if trafficFlights.isEmpty && trafficSegments.isEmpty {
                animator.stop()
            } else {
                animator.launch(trafficFlights)
            }
            coordinator.appliedTrafficFlights = trafficFlights
        }

        // Heatmap cells are a coarse, bucketed, capped summary (see
        // HeatmapGrid and MapTabView.updateHeatmapCells) — at most a few
        // hundred shapes. Still, this update runs on EVERY SwiftUI
        // re-render of the map (each region change included), and removing
        // and re-adding ~300 overlays per pan/zoom was pure churn. Rebuild
        // only when the cells themselves changed.
        let heatmapSignature = heatmapCells.map { "\($0.id):\($0.averageSNR)" }.joined(separator: ",")
        if coordinator.appliedHeatmapSignature != heatmapSignature {
            let existingHeatmapCircles = mapView.overlays.compactMap { $0 as? ColoredCircleOverlay }
            mapView.removeOverlays(existingHeatmapCircles)
            for cell in heatmapCells {
                let circle = ColoredCircleOverlay(center: cell.coordinate, radius: 20)
                circle.fillColor = PlatformColor(heatmapColor(cell.averageSNR))
                mapView.addOverlay(circle, level: .aboveLabels)
            }
            coordinator.appliedHeatmapSignature = heatmapSignature
        }

        // The contact sheet is driven by `selectedContact`; when it is
        // dismissed (binding set back to nil) MKMapView still has the
        // annotation selected, so tapping the same marker again did nothing
        // (no new didSelect) until some other marker was tapped first.
        if selectedContact == nil, !mapView.selectedAnnotations.isEmpty {
            for annotation in mapView.selectedAnnotations where annotation is ContactAnnotation {
                mapView.deselectAnnotation(annotation, animated: false)
            }
        }

        // Three earlier attempts at this block — reordering it ahead of
        // the initial framing below, forcing a region "refresh", then
        // having initialMapRegion frame a region covering both the
        // node's and the phone's location — all turned out not to fully
        // fix this, confirmed live each time. The real cause (per Apple's
        // MKMapView.view(for:) docs: an annotation outside the visible
        // region never gets a view created for it at all) was right,
        // but the third fix only covers the case where BOTH locations are
        // already known at the moment initialMapRegion's one-shot framing
        // fires. The node's GPS (a quick BLE query) typically resolves
        // before the phone's own location (an async CoreLocation
        // authorization + fix) — so the one-shot framing can still fire
        // using ONLY the node's point, locking in before the phone's
        // location is ready, which is the exact same race this was
        // supposed to prevent, just one layer deeper. Rather than try to
        // out-guess the timing again, this is now unconditional: whenever
        // the own-location annotation is newly added (not merely moved)
        // and it isn't inside whatever the current region happens to be
        // — regardless of how or when that region got set — expand the
        // region to include it. This can't miss the timing race because
        // it isn't trying to predict it.
        let ownAnnotations = mapView.annotations.compactMap { $0 as? OwnLocationAnnotation }
        if let ownLocation {
            if let existing = ownAnnotations.first {
                existing.coordinate = ownLocation
            } else {
                mapView.addAnnotation(OwnLocationAnnotation(coordinate: ownLocation))
                if !mapView.region.contains(ownLocation) {
                    mapView.setRegion(mapView.region.including(ownLocation), animated: coordinator.hasSetInitialRegion)
                }
            }
        } else {
            mapView.removeAnnotations(ownAnnotations)
        }

        // One-shot initial framing — an offline pack already set its own
        // bounding region in makeMapView above, so this only applies to
        // live mode, and only until the first time it succeeds. After
        // every annotation above is added (not before), so that if this
        // is the same pass that both resolve in, the own-location
        // annotation already exists before the camera moves to include it
        // — see MapContentView.initialMapRegion for how that region is
        // computed to always include it regardless of pass timing.
        if overlay == nil, !coordinator.hasSetInitialRegion, let initialRegion {
            coordinator.hasSetInitialRegion = true
            mapView.setRegion(initialRegion, animated: false)
        }

        if coordinator.lastRecenterRequest != recenterRequest, let target = recenterLocation ?? ownLocation {
            coordinator.lastRecenterRequest = recenterRequest
            mapView.setCenter(target, animated: true)
        }
    }

    #if os(iOS)
    func makeUIView(context: Context) -> MKMapView { makeMapView(coordinator: context.coordinator) }
    static func dismantleUIView(_ mapView: MKMapView, coordinator: Coordinator) {
        coordinator.packetAnimator?.stop()
    }
    func updateUIView(_ mapView: MKMapView, context: Context) { updateMapView(mapView, coordinator: context.coordinator) }
    #elseif os(macOS)
    func makeNSView(context: Context) -> MKMapView { makeMapView(coordinator: context.coordinator) }
    static func dismantleNSView(_ mapView: MKMapView, coordinator: Coordinator) {
        coordinator.packetAnimator?.stop()
    }
    func updateNSView(_ mapView: MKMapView, context: Context) { updateMapView(mapView, coordinator: context.coordinator) }
    #endif

    /// Plain MKCircle carries no per-instance styling, so this adds the one
    /// field the renderer needs to color each heatmap cell independently.
    final class ColoredCircleOverlay: MKCircle {
        // fileprivate, not the property's natural internal default: its
        // type (PlatformColor) is a private typealias, and Swift requires
        // a property's access level to not exceed its type's — fileprivate
        // is the narrowest level that still reaches both call sites below
        // (updateMapView and Coordinator.mapView(_:rendererFor:)), which
        // are sibling nested types in this same file.
        fileprivate var fillColor: PlatformColor = .gray
    }

    /// One hop of a traced route, coloured by its SNR (see TraceRoute).
    final class RouteSegmentOverlay: MKPolyline {
        // fileprivate for the same reason as ColoredCircleOverlay.fillColor.
        fileprivate var strokeColor: PlatformColor = .gray
        /// Ends at a guessed hop (see TraceRoute.Segment.isEstimated).
        fileprivate var isEstimated = false
    }

    final class TrafficSegmentOverlay: MKPolyline {
        fileprivate var strokeColor: PlatformColor = .gray
    }
    /// Distinguishes the measure-tool's line from the local-track polyline
    /// in `rendererFor overlay:` below — both are plain `MKPolyline`s
    /// otherwise, and they need different colors/styles.
    final class MeasureOverlay: MKPolyline {}

    struct ContactPin: Equatable {
        let id: String
        let latitude, longitude: Double
        let icon: String
        let color: Color
        let name: String
    }

    final class ContactAnnotation: NSObject, MKAnnotation {
        let contactID: String
        let contact: PersistedContact
        // Captured at creation, not live-computed: this is compared against
        // a freshly computed signature each update pass specifically to
        // detect staleness (position/icon/color changed since this
        // annotation was added) and decide whether to remove + re-add it.
        // Needed because `coordinate` below is a plain computed property,
        // not `@objc dynamic` — MapKit reads it once at add time and has no
        // way to know it should look again, and `viewFor:` (where
        // icon/color get set) is likewise only called once per annotation
        // that stays on the map.
        let signature: ContactPin
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: contact.latitude, longitude: contact.longitude) }
        var title: String? { contact.advertisedName }

        init(contact: PersistedContact, signature: ContactPin) {
            self.contactID = contact.id
            self.contact = contact
            self.signature = signature
        }
    }

    /// A node heard advertising that isn't in the companion's contacts.
    final class HeardNodeAnnotation: NSObject, MKAnnotation {
        let keyHex: String
        let typeRawValue: UInt8
        let signature: String
        let coordinate: CLLocationCoordinate2D
        let title: String?
        let subtitle: String?

        init?(_ entry: HeardNodeDirectory.Entry) {
            guard let latitude = entry.latitude, let longitude = entry.longitude else { return nil }
            keyHex = entry.publicKeyHex
            typeRawValue = entry.typeRawValue
            coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            title = entry.name
            let heard = entry.lastHeard.formatted(.relative(presentation: .named))
            subtitle = String(localized: "Heard \(heard) · not a contact")
            signature = Self.signature(for: entry) ?? ""
        }

        /// Minute resolution: the relative "heard" text alone would churn
        /// every pass and re-add every marker. Nil for an entry without a
        /// position, which gets no pin.
        static func signature(for entry: HeardNodeDirectory.Entry) -> String? {
            guard let latitude = entry.latitude, let longitude = entry.longitude else { return nil }
            return "\(latitude),\(longitude)|\(entry.typeRawValue)|\(entry.name)|\(Int(entry.lastHeard.timeIntervalSince1970 / 60))"
        }
    }

    final class OwnLocationAnnotation: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        var title: String? { "You" }

        init(coordinate: CLLocationCoordinate2D) {
            self.coordinate = coordinate
        }
    }

    final class WaypointAnnotation: NSObject, MKAnnotation {
        let waypointID: UUID
        let waypoint: MapWaypoint
        // Same rationale as ContactAnnotation.signature.
        let signature: String
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: waypoint.latitude, longitude: waypoint.longitude) }
        var title: String? { waypoint.name }
        var subtitle: String? { waypoint.waypointType }

        init(waypoint: MapWaypoint, signature: String) {
            self.waypointID = waypoint.id
            self.waypoint = waypoint
            self.signature = signature
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MeshMapView
        var lastRecenterRequest: UUID?
        var hasSetInitialRegion = false
        var appliedOverlay: MKTileOverlay?
        /// See the heatmap block in `updateMapView`.
        var appliedHeatmapSignature: String?
        /// See the route block in `updateMapView`.
        var appliedRouteSegments: [TraceRoute.Segment] = []
        var appliedTrafficSegments: [LiveTraffic.Segment] = []
        var appliedTrafficFlights: [LiveTraffic.Flight] = []
        /// See the pin diff in `updateMapView`.
        var appliedContactsKey: [ContactPin]?
        var appliedHeardNodes: [HeardNodeDirectory.Entry] = []
        /// Created the first time there's traffic to animate.
        var packetAnimator: TrafficPacketAnimator?
        /// Nil until the first update applies the chosen style.
        var appliedMapStyle: MapStyleOption?
        var appliedTrackSignature: String?
        var appliedMeasureSignature: String?

        init(_ parent: MeshMapView) {
            self.parent = parent
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let trafficSegment = overlay as? TrafficSegmentOverlay {
                // Faint at the sending end, full color at the receiving end,
                // so each hop shows which way the packet went.
                let renderer = MKGradientPolylineRenderer(polyline: trafficSegment)
                renderer.setColors([trafficSegment.strokeColor.withAlphaComponent(0.15), trafficSegment.strokeColor], locations: [0, 1])
                renderer.lineWidth = 3.5
                renderer.lineCap = .round
                return renderer
            }
            if let routeSegment = overlay as? RouteSegmentOverlay {
                let renderer = MKPolylineRenderer(polyline: routeSegment)
                renderer.strokeColor = routeSegment.strokeColor
                renderer.lineWidth = 5
                renderer.lineCap = .round
                if routeSegment.isEstimated {
                    renderer.lineDashPattern = [2, 10]
                }
                return renderer
            }
            if let measureLine = overlay as? MeasureOverlay {
                let renderer = MKPolylineRenderer(polyline: measureLine)
                renderer.strokeColor = PlatformColor(.orange)
                renderer.lineWidth = 3
                renderer.lineDashPattern = [6, 6]
                return renderer
            }
            if let track = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: track)
                renderer.strokeColor = PlatformColor(.blue)
                renderer.lineWidth = 4
                return renderer
            }
            if let heatmapCircle = overlay as? ColoredCircleOverlay {
                let renderer = MKCircleRenderer(circle: heatmapCircle)
                renderer.fillColor = heatmapCircle.fillColor.withAlphaComponent(0.35)
                renderer.strokeColor = .clear
                return renderer
            }
            guard let tileOverlay = overlay as? MKTileOverlay else { return MKOverlayRenderer(overlay: overlay) }
            return MKTileOverlayRenderer(tileOverlay: tileOverlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            // Collapses overlapping ContactAnnotations into a single "+N"
            // badge — the whole reason this view exists instead of
            // SwiftUI's Map. MapKit decides when a collision actually
            // occurs; this just has to supply a view for the cluster it
            // creates, the same way it supplies one for a plain annotation.
            if let cluster = annotation as? MKClusterAnnotation {
                let identifier = "cluster"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: identifier)
                view.annotation = cluster
                view.markerTintColor = PlatformColor(Color.accentColor)
                view.glyphText = "\(cluster.memberAnnotations.count)"
                view.canShowCallout = true
                return view
            }
            if let contactAnnotation = annotation as? ContactAnnotation {
                let identifier = "contactPin"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MKAnnotationView(annotation: contactAnnotation, reuseIdentifier: identifier)
                view.annotation = contactAnnotation
                let contact = contactAnnotation.contact
                let ring = parent.markerColor(contact)
                let fill = contact.avatarColorHex.flatMap(Color.init(hexRGB:)) ?? NodeTypeColors.color(forTypeRawValue: contact.typeRawValue)
                view.image = NodePinImage.image(
                    typeRawValue: contact.typeRawValue, fill: fill, ring: ring,
                    photo: contact.avatarImageData, dimmed: false,
                    cacheKey: "c|\(contact.typeRawValue)|\(contact.avatarColorHex ?? "-")|\(ring)|\(contact.avatarImageData.map { "\(contact.id)#\($0.count)" } ?? "-")|\(fill)"
                )
                view.canShowCallout = true
                view.clusteringIdentifier = "contact"
                // A plain MKAnnotationView defaults to .required, which
                // never declutters; this lets overlapping pins cluster.
                view.displayPriority = .defaultHigh
                view.collisionMode = .circle
                return view
            }
            if let heard = annotation as? HeardNodeAnnotation {
                let identifier = "heardPin"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MKAnnotationView(annotation: heard, reuseIdentifier: identifier)
                view.annotation = heard
                view.image = NodePinImage.image(
                    typeRawValue: heard.typeRawValue, fill: .gray, ring: nil, photo: nil, dimmed: true,
                    cacheKey: "h|\(heard.typeRawValue)"
                )
                view.canShowCallout = true
                // Same cluster as contacts, so a dense area still collapses
                // into one "+N" badge whichever kind its markers are.
                view.clusteringIdentifier = "contact"
                view.displayPriority = .defaultLow
                view.collisionMode = .circle
                return view
            }
            if annotation is OwnLocationAnnotation {
                let identifier = "own"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.glyphImage = PlatformImage(systemName: "location.fill")
                view.markerTintColor = PlatformColor(.blue)
                view.canShowCallout = false
                // The actual, confirmed root cause of five straight reports
                // that this marker "doesn't show up": MKMarkerAnnotationView
                // defaults to displayPriority .defaultLow (confirmed via
                // DocumentationSearch, not inferred) — "removed from the map
                // when its bounds collide with the bounds of another view
                // with a higher priority [or an EQUAL one]." Every
                // ContactAnnotation on this map (confirmed live: "I see a
                // lot of repeaters, nodes, etc.") is the same MKMarkerAnnotationView
                // type with the same unset-and-therefore-low priority, so
                // MapKit's own built-in decluttering was silently culling
                // this marker whenever it visually collided with any one of
                // them — nothing to do with region framing, GPS, or timing,
                // which is exactly why four separate fixes aimed at those
                // never moved the needle. .required means "always visible,
                // does not participate in clustering" per its own doc.
                view.displayPriority = .required
                // ...and the other half of that: a .required view still
                // takes part in collisions, so every contact marker
                // (.defaultLow) overlapping it got culled instead. At the
                // map's opening ~50-mile framing, that's every node within
                // a mile or so of the phone — on a small mesh, all of
                // them, leaving only this marker on screen. Not colliding
                // at all keeps this marker visible without hiding nodes.
                view.collisionMode = .none
                return view
            }
            if annotation is WaypointAnnotation {
                let identifier = "waypoint"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.glyphImage = PlatformImage(systemName: "mappin.circle.fill")
                view.markerTintColor = PlatformColor(.purple)
                view.canShowCallout = true
                return view
            }
            return nil
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            // Tapping a cluster's "+N" badge doesn't zoom in on its own —
            // MapKit only decides WHEN a collision clusters, not what
            // happens when you tap the result. Deselect immediately so the
            // (about to vanish) cluster annotation doesn't stay "selected".
            if let cluster = view.annotation as? MKClusterAnnotation {
                mapView.deselectAnnotation(cluster, animated: false)
                zoomToFit(cluster.memberAnnotations, in: mapView)
                return
            }
            guard let contactAnnotation = view.annotation as? ContactAnnotation else { return }
            parent.selectedContact = contactAnnotation.contact
        }

        /// Frames every member of a tapped cluster, padded generously and
        /// floored to a minimum span — without the floor, a cluster whose
        /// members are essentially colocated would compute a near-zero
        /// span and the map wouldn't look like it moved at all.
        private func zoomToFit(_ annotations: [MKAnnotation], in mapView: MKMapView) {
            guard !annotations.isEmpty else { return }
            var minLatitude = 90.0, maxLatitude = -90.0
            var minLongitude = 180.0, maxLongitude = -180.0
            for annotation in annotations {
                let coordinate = annotation.coordinate
                minLatitude = min(minLatitude, coordinate.latitude)
                maxLatitude = max(maxLatitude, coordinate.latitude)
                minLongitude = min(minLongitude, coordinate.longitude)
                maxLongitude = max(maxLongitude, coordinate.longitude)
            }
            let center = CLLocationCoordinate2D(
                latitude: (minLatitude + maxLatitude) / 2,
                longitude: (minLongitude + maxLongitude) / 2
            )
            let minimumSpan = 0.01
            let span = MKCoordinateSpan(
                latitudeDelta: max((maxLatitude - minLatitude) * 2.5, minimumSpan),
                longitudeDelta: max((maxLongitude - minLongitude) * 2.5, minimumSpan)
            )
            mapView.setRegion(MKCoordinateRegion(center: center, span: span), animated: true)
        }

        func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
            guard view.annotation is ContactAnnotation else { return }
            parent.selectedContact = nil
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            parent.visibleRegion = mapView.region
        }

        /// Only acts while the measure tool is on — otherwise this gesture
        /// recognizer is permanently attached but silently does nothing, so
        /// ordinary panning/annotation taps are never affected.
        #if os(iOS)
        @objc func handleMapTap(_ gesture: UITapGestureRecognizer) {
            guard parent.isMeasuring, let mapView = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: mapView)
            parent.onMapTap(mapView.convert(point, toCoordinateFrom: mapView))
        }
        #elseif os(macOS)
        @objc func handleMapTap(_ gesture: NSClickGestureRecognizer) {
            guard parent.isMeasuring, let mapView = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: mapView)
            parent.onMapTap(mapView.convert(point, toCoordinateFrom: mapView))
        }
        #endif
    }
}

// PlatformImage (UIImage/NSImage) is already defined project-wide in
// ImageTransferService.swift — reused here, not redeclared.
#if os(iOS)
private typealias PlatformColor = UIColor
#elseif os(macOS)
private typealias PlatformColor = NSColor
#endif

// On iOS, UIImage already provides init?(systemName:). Declaring a
// same-signature convenience init in an extension would shadow it and
// recurse infinitely, so only macOS needs the shim.
#if os(macOS)
private extension PlatformImage {
    convenience init?(systemName: String) {
        self.init(systemSymbolName: systemName, accessibilityDescription: nil)
    }
}
#endif
