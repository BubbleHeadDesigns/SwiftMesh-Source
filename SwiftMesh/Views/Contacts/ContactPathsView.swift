import MapKit
import MeshCore
import SwiftData
import SwiftUI

struct ContactPathsView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let contact: PersistedContact
    @Query private var contacts: [PersistedContact]
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var restoring = false
    @State private var testing = false
    @State private var testResult: String?
    @State private var status: String?
    @State private var clearing = false
    @State private var clearRadio = false
    private let history = RouteHistory.shared
    private var profile: String { contact.deviceProfileID }
    private var key: Data { Data(hexString: contact.publicKeyHex) ?? Data() }
    private var enabled: Bool { history.locationEnabled(profile) }
    @Environment(\.scenePhase) private var scenePhase
    @State private var eligibilityClock = Date.distantPast
    @State private var expiredFix: Date?
    private var fixTimestamp: Date? {
        enabled && network != nil ? LocationManager.shared.currentFixTimestamp : nil
    }
    private var here: RouteOrigin? {
        guard let stamp = fixTimestamp, stamp != expiredFix else { return nil }
        return RouteOrigin.current()
    }
    private var network: RouteNetwork? {
        guard connection.profileID == profile, connection.state == .connected,
              let info = connection.selfInfo else { return nil }
        return RouteNetwork(info)
    }

    var body: some View {
        let rows = history.history(profile: profile, contact: key)
        let now = max(eligibilityClock, Date.now)
        let next = ContactRoute.eligibilityChanges(for: rows).first { $0 > now }
        paths(rows, now: now)
            .task(id: next) {
                guard let next else { return }
                // Bound the sleep even if a saved timestamp is far in the future.
                let delay = min(90 * 86_400, max(0, next.timeIntervalSinceNow))
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
                if !Task.isCancelled { eligibilityClock = .now }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { eligibilityClock = .now }
            }
    }

    private func paths(_ rows: [ContactRoute], now: Date) -> some View {
        let selected = rows.first(where: { $0.id == selection }) ?? rows.first
        return NavigationStack {
            Form {
                Section {
                    Toggle("Save route origins for this radio", isOn: Binding(
                        get: { enabled }, set: { history.setLocation($0, profile: profile) }))
                    if enabled {
                        TimelineView(.periodic(from: .now, by: 10)) { context in
                            Text(locationStatus(now: context.date)).font(.callout)
                        }
                        if network != nil && LocationManager.shared.authorizedForOrigins {
                            Button("Refresh Location") { history.refreshOrigin(for: profile) }
                        }
                    }
                    if let error = history.error { Text(error).foregroundStyle(.red) }
                    if history.loadFailed {
                        Button("Retry Loading History") { history.retryLoading() }
                    } else if history.hasUnsavedChanges {
                        Button("Retry Saving History") { history.retrySaving() }
                    }
                } footer: {
                    Text("While connected, use this device’s location for route history and nearby node retention. Turning this off leaves saved origins until you clear history.")
                }
                probeSection(selected, now: now)
                if let selected {
                    recommendation(now: now)
                    Section("Selected path") {
                        summary(selected, now: now)
                        RouteDiagram(route: selected, contact: contact,
                            index: RepeaterIndexCache.shared.index(for: contacts.filter { $0.deviceProfileID == profile }))
                        Button(restoring ? "Verifying…" : "Restore Outbound Path") {
                            Task { await restore(selected) }
                        }
                        .disabled(!selected.canRestore(on: network, now: now))
                        if let status { Text(status).font(.callout) }
                    }
                    Section("History") {
                        ForEach(rows) { row in
                            Button {
                                selection = row.id
                                status = nil
                            } label: {
                                HStack {
                                    summary(row, now: now)
                                    Spacer()
                                    if selected.id == row.id {
                                        Image(systemName: "checkmark").accessibilityLabel("Selected")
                                    }
                                }
                            }
                        }
                    }
                } else if !history.loadFailed {
                    ContentUnavailableView("No Saved Paths", systemImage: "point.3.connected.trianglepath.dotted",
                        description: Text("A direct reply to a route test, status or telemetry request, message, room post or login can save a path. Flood replies can discover a path for the next test."))
                }
                Section {
                    if !rows.isEmpty {
                        Button("Clear This Contact’s History", role: .destructive) { clearRadio = false; clearing = true }
                    }
                    Button("Clear All History for This Radio", role: .destructive) { clearRadio = true; clearing = true }
                } footer: {
                    Text("Clearing local history also removes its saved locations. The radio’s current path stays unchanged.")
                }
                .disabled(history.loadFailed)
            }
            .disabled(restoring || testing)
            .formStyle(.grouped)
            .navigationTitle("Paths · \(contact.advertisedName)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(restoring || testing)
                }
            }
            .confirmationDialog(clearRadio ? "Clear all paths for this radio?" : "Clear paths for this contact?",
                                isPresented: $clearing, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) {
                    history.clear(profile: profile, contact: clearRadio ? nil : key)
                    testResult = nil
                    status = nil
                    selection = nil
                }
            }
        }
        .interactiveDismissDisabled(restoring || testing)
        .task(id: fixTimestamp) {
            // Refresh the suggestion and all history scores even when no
            // replacement fix arrives while the sheet is open.
            guard let stamp = fixTimestamp else { return }
            let remaining = stamp.timeIntervalSinceNow + RouteOrigin.maximumAge
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            if !Task.isCancelled { expiredFix = stamp }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 580, minHeight: 540, idealHeight: 700)
        #endif
    }

    private func probeSection(_ selected: ContactRoute?, now: Date) -> some View {
        let target = RouteProbe.Target(contact, network: network)
        let active = OutboundPath(contact)
        let probe = RouteProbe(type: contact.typeRawValue)
        let isCurrent = selected?.path == active && selected?.network == network && selected != nil
        return Section {
            LabeledContent("Current path", value: active.map {
                $0.hops.isEmpty ? "Direct · zero hops" : $0.hops.joined(separator: " → ")
            } ?? (contact.isFloodPath ? "Flood" : "Unknown"))
            if let probe {
                Button(testing ? "Testing…" : "Test Route", systemImage: "antenna.radiowaves.left.and.right") {
                    guard !testing, let target else { return }
                    testing = true
                    testResult = nil
                    status = nil
                    Task {
                        defer { testing = false }
                        testResult = await probe.run(connection: connection, contact: contact,
                            target: target, services: services)
                    }
                }
                .disabled(target == nil)
                if let testResult { Text(testResult) }
            }
            if let notice = history.latest(profile: profile, contact: key) {
                Text(notice).font(.callout)
            }
        } header: {
            Text("Route diagnostics")
        } footer: {
            if let probe {
                Text(probe == .telemetry
                    ? "Sends one telemetry request on the current path. No automatic retry."
                    : "Sends one status request on the current path. No login or automatic retry.")
                if contact.isFloodPath {
                    Text("This request will flood. If the radio learns a path, test again to confirm it.")
                } else if let selected, !isCurrent {
                    if selected.canRestore(on: network, now: now) {
                        Text("The selected path differs from the current one. Restore it first to test that path.")
                    } else {
                        Text("The selected path is unavailable for restore. Test Route uses the current path.")
                    }
                }
            } else {
                Text("Route tests support repeaters, rooms and sensors. Direct messages can confirm a chat path.")
            }
        }
    }

    private func locationStatus(now: Date) -> LocalizedStringKey {
        guard network != nil else { return "Connect this radio to record origins." }
        let gps = LocationManager.shared
        if gps.authorizationStatus == .notDetermined { return "Waiting for location permission." }
        guard gps.authorizedForOrigins else { return "Location access is unavailable. Check Location Services for SwiftMesh." }
        guard let stamp = gps.currentFixTimestamp, let accuracy = gps.currentHorizontalAccuracy,
              accuracy.isFinite, accuracy >= 0 else { return "Waiting for a location fix." }
        let age = max(0, Int(now.timeIntervalSince(stamp)))
        if age > 120 { return "Last location is \(age) seconds old. Waiting for a fresh fix." }
        if accuracy > 200 { return "Accuracy ±\(Int(min(accuracy, 1000000))) m. Need 200 m or better. Check Precise Location." }
        guard here != nil else { return "Waiting for a valid location." }
        return "Ready to save origins · ±\(Int(accuracy)) m · \(age) seconds ago"
    }

    private func recommendation(now: Date) -> some View {
        Section {
            if let network, let suggestion = history.recommendation(
                profile: profile, contact: key, network: network, here: here, now: now
            ) {
                RouteRecommendationSummary(suggestion: suggestion)
                Button("Find Best Route", systemImage: "scope") {
                    guard let best = history.best(profile: profile, contact: key, network: network, here: here) else {
                        status = "No recent matching path."
                        return
                    }
                    selection = best.id
                    status = nil
                }
                Text(here == nil ? "Ranking without your location." : "Closer saved origins receive a higher score.")
            } else {
                Text(network == nil ? "Connect this radio to compare paths." : "No matching path succeeded in the last 90 days.")
            }
        } footer: {
            Text("Scores favor reliability adjusted for sample size (45%), proximity (30%), freshness (20%) and fewer hops (5%). Mixed retries are excluded. Selecting a path makes no radio changes.")
        }
    }

    private func summary(_ row: ContactRoute, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.path.hops.isEmpty ? "Direct · zero hops" : row.path.hops.joined(separator: " → "))
                .font(.system(.body, design: .monospaced))
            Text("Successes \(row.successes) · Timeouts \(row.failures) · \(row.lastSuccess.formatted())")
            if let origin = row.origin {
                Text("Origin accuracy ±\(Int(origin.accuracy)) m")
                if let distance = row.distance(from: here) {
                    Text("Origin \(distance / 1000, specifier: "%.2f") km away")
                }
            } else { Text("Origin unknown") }
            if let score = row.score(from: here, now: now) {
                if row.network == network { Text("Score \(Int(score * 100))/100") }
                else { Text("Requires original radio and matching settings") }
            } else { Text("Outside the 90-day window") }
        }
        .font(.caption)
    }

    private func restore(_ route: ContactRoute) async {
        guard !restoring else { return }
        restoring = true
        status = nil
        defer { restoring = false }
        let operation = history.beginOperation(profile: profile, contact: key)
        do {
            guard let session = connection.currentSession, await connection.refreshNodeInfo() else {
                throw RouteRestore.Failure.incompatible
            }
            let outcome = try await RouteRestore.apply(route, profile: profile, key: key, currentNetwork: {
                guard connection.currentSession === session, operation.isValid,
                      history.routes.contains(where: { $0.id == route.id }) else { return nil }
                return network
            }, read: { try await session.getContact(publicKey: route.contactKey) },
               write: { try await session.addContact($0) },
               mirror: { services.contacts.mirror($0, deviceProfileID: route.profile) })
            status = outcome == .alreadyActive
                ? "The radio already uses this path. No write was needed. Delivery has not been tested."
                : "Radio readback confirmed the outbound path. Delivery has not been tested."
        } catch { status = error.localizedDescription }
    }
}

struct RouteRecommendationSummary: View {
    let suggestion: RouteRecommendation

    private func label(_ route: ContactRoute) -> String {
        let hops = route.path.hops
        return hops.isEmpty ? "Direct" : hops.joined(separator: " → ")
    }

    private var explanation: Text {
        guard let alternative = suggestion.alternative else {
            return Text("Only one compatible path has a recent success.")
        }
        let other = label(alternative)
        switch suggestion.reason {
        case .tied: return Text("Same score as \(other).")
        case .reliability: return Text("Higher reliability score than \(other).")
        case .proximity: return Text("Its saved origin is closer than the one for \(other).")
        case .availableOrigin: return Text("This path has a saved origin. \(other) has none.")
        case .freshness: return Text("It worked more recently than \(other).")
        case .fewerHops: return Text("It uses fewer hops than \(other).")
        case .onlyPath: return Text("Only one compatible path has a recent success.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Suggested path · \(label(suggestion.route))").font(.headline)
            explanation.font(.subheadline)
            if suggestion.limitedEvidence {
                Label("Limited evidence. Fewer than three successes.", systemImage: "info.circle")
                    .font(.caption)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct RouteDiagram: View {
    let route: ContactRoute
    let contact: PersistedContact
    let index: RepeaterResolver.Index

    struct Stop: Identifiable {
        let id: Int
        let label: String
        let coordinate: CLLocationCoordinate2D?
        var directoryOnly = false

        func segment(from previous: Stop) -> [CLLocationCoordinate2D]? {
            guard id == previous.id + 1, !directoryOnly, !previous.directoryOnly,
                  let start = previous.coordinate, let end = coordinate else { return nil }
            return [start, end]
        }
    }

    var stops: [Stop] {
        var points = [Stop(id: 0, label: "Origin", coordinate: route.origin?.coordinate)]
        for prefix in route.path.hops {
            let matches = index.relays(matching: prefix)
            let node = matches.count == 1 ? matches.first : nil
            let name = node?.name ?? (matches.isEmpty ? "Unknown" : "Ambiguous")
            var point: CLLocationCoordinate2D?
            if let lat = node?.latitude, let lon = node?.longitude {
                point = coordinate(lat, lon)
            }
            let directoryOnly = node?.fromMap == true
            let source = directoryOnly ? " · map only" : ""
            points.append(Stop(id: points.count, label: "\(points.count). \(name) · \(prefix)\(source)",
                               coordinate: point, directoryOnly: directoryOnly))
        }
        points.append(Stop(id: points.count, label: contact.advertisedName,
                           coordinate: coordinate(contact.latitude, contact.longitude)))
        return points
    }

    private func coordinate(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D? {
        let point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        return (lat != 0 || lon != 0) && CLLocationCoordinate2DIsValid(point) ? point : nil
    }

    var body: some View {
        let points = stops
        if points.contains(where: { $0.coordinate != nil }) {
            GeometryReader { geometry in
                if geometry.size.width > 1 && geometry.size.height > 1 {
                    routeMap(points)
                }
            }
            .frame(height: 230)
        }
        ForEach(points) { stop in
            Text(stop.label + (stop.coordinate == nil ? " · no position" : ""))
        }
        Text("Hops are inferred from current prefix matches. Lines stop at missing, ambiguous or map-only relays.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func routeMap(_ points: [Stop]) -> some View {
        Map {
            if let origin = route.origin {
                MapCircle(center: origin.coordinate, radius: max(1, origin.accuracy))
                    .foregroundStyle(.blue.opacity(0.2))
            }
            ForEach(points) { stop in
                if let point = stop.coordinate {
                    Marker(stop.label, coordinate: point)
                        .tint(stop.directoryOnly ? .orange : .blue)
                    if stop.id > 0, let segment = stop.segment(from: points[stop.id - 1]) {
                        MapPolyline(coordinates: segment).stroke(.blue, lineWidth: 3)
                    }
                }
            }
        }
        .id(route.id)
    }
}
