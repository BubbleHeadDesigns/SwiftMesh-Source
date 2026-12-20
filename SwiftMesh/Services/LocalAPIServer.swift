//
//  LocalAPIServer.swift
//  SwiftMesh
//
//  Optional local HTTP API (Settings > Local API) for scripting/automation
//  tools that want SwiftMesh status or to send a mesh message from a
//  script, matching what CoreSense/meshcore-gui/RemoteTerm/MC-WebUI offer
//  as their own local APIs.
//
//  macOS only, deliberately: this is a listening TCP socket accepting
//  inbound connections, and on iOS that would need Local Network
//  permission (NSLocalNetworkUsageDescription) plus surviving background
//  suspension to be reachable from anything but the app itself — neither
//  is worth the complexity for a feature every one of the reference apps
//  above ships as a desktop-only tool anyway. macOS has no such
//  restriction: a normal listening socket on a Mac someone's actually
//  sitting at (or SSH'd into) is exactly the environment these tools run
//  in.
//
//  Every request must carry `Authorization: Bearer <token>` matching
//  LocalAPISettingsStore.token — unlike the MQTT bridge (which is
//  deliberately publish-only), this API can send a mesh message on the
//  caller's behalf, so it is authenticated rather than open. By default it
//  binds to loopback only (scripts on this Mac); "Allow access from other
//  devices on the network" (LocalAPISettingsStore.allowLANAccess) opens it
//  to the LAN for the Home Assistant / Node-RED case. That is opt-in
//  because the transport is plaintext HTTP: a bearer token on the LAN can
//  be sniffed and replayed by anyone on the same network.
//

#if os(macOS)
import Foundation
import Network
import SwiftData
import Observation

@MainActor
@Observable
final class LocalAPIServer {
    // A shared static reference, read directly rather than injected via
    // `.environment(_:)` — that fatal-errored live in this exact app for
    // ActionToastCenter (see its own doc comment): environment lookup
    // crashes when a view is evaluated in a "detached hosting context",
    // which the Settings sheet apparently is. Confirmed live here too: a
    // process sample of a hung SwiftMesh, right after opening Settings,
    // showed the main thread parked inside Swift's fatal-error reporting
    // path underneath `EnvironmentValues.subscript.getter`.
    static let metricsPreference = "localAPIShareTelemetryMetrics"
    private static weak var activeInstance: LocalAPIServer?
    static var shared: LocalAPIServer? { activeInstance }

    private let hub: DeviceHub
    private let modelContext: ModelContext
    private var listener: NWListener?

    private(set) var isRunning = false
    private(set) var lastError: String?

    init(hub: DeviceHub, modelContext: ModelContext) {
        self.hub = hub
        self.modelContext = modelContext
        Self.activeInstance = self
    }

    func applySettingsChanged() {
        stop()
        guard LocalAPISettingsStore.isEnabled else { return }
        start(port: LocalAPISettingsStore.port)
    }

    private func start(port: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            lastError = "Invalid port"
            return
        }
        do {
            let parameters = NWParameters.tcp
            let newListener: NWListener
            if LocalAPISettingsStore.allowLANAccess {
                newListener = try NWListener(using: parameters, on: nwPort)
            } else {
                // Loopback only. `requiredLocalEndpoint` is the documented
                // way to pin an NWListener to one address. It already carries
                // the port, so the listener must not be given it again:
                // passing both fails with POSIX 22 (Invalid argument).
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
                newListener = try NWListener(using: parameters)
            }
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.isRunning = true
                        self?.lastError = nil
                    case let .failed(error):
                        self?.isRunning = false
                        self?.lastError = error.localizedDescription
                    default:
                        break
                    }
                }
            }
            newListener.start(queue: .main)
            listener = newListener
        } catch {
            lastError = error.userSentence
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    // A client that never sends \r\n\r\n, claims a huge Content-Length, or
    // just keeps streaming data has no authentication check to stop it —
    // `handle(_:)`'s bearer-token check only runs once a full request has
    // been parsed. Without a hard cap and a deadline, `readRequest` below
    // would accumulate `combined` without bound, on the main actor,
    // reachable by anyone who can reach the port (loopback only by default;
    // every interface when LAN access is on). Every legitimate request this
    // server handles is a small status/message JSON payload, so both limits
    // are generous, not tight.
    private static let maxRequestBytes = 65536
    private static let requestDeadline: Duration = .seconds(10)
    /// Per-connection limits alone don't stop thousands of slow connections,
    /// each holding up to 64 KB for 10 s, exhausting memory and file
    /// descriptors (and with them MQTT, TAK and companion networking). Real
    /// clients are a script or Home Assistant making one request at a time.
    private static let maxConcurrentConnections = 16
    private var openConnections: Set<ObjectIdentifier> = []

    private func accept(_ connection: NWConnection) {
        guard openConnections.count < Self.maxConcurrentConnections else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        openConnections.insert(id)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                // Runs on .main, the queue every connection here starts on.
                MainActor.assumeIsolated { _ = self?.openConnections.remove(id) }
            default:
                break
            }
        }
        connection.start(queue: .main)
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: Self.requestDeadline)
            guard !Task.isCancelled else { return }
            connection.cancel()
        }
        readRequest(from: connection, buffer: Data(), deadline: deadline)
    }

    /// A request is small (status/message JSON, never a file upload), so
    /// this reads until it has the full header block plus, if a
    /// Content-Length is present, that many additional body bytes — no
    /// chunked-encoding support, which nothing this server's clients send.
    private func readRequest(from connection: NWConnection, buffer: Data, deadline: Task<Void, Never>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            // The connection was started on the main queue (see accept), so
            // this callback runs on the main thread; say so to the compiler
            // instead of hopping, which would reorder reads.
            MainActor.assumeIsolated {
                guard let self else { return }
                var combined = buffer
                if let data { combined.append(data) }

                if error != nil || (isComplete && data == nil) {
                    deadline.cancel()
                    connection.cancel()
                    return
                }

                guard combined.count <= Self.maxRequestBytes else {
                    deadline.cancel()
                    connection.cancel()
                    return
                }

                if let request = HTTPRequestParser.parse(combined) {
                    deadline.cancel()
                    Task { @MainActor in
                        let response = await self.handle(request)
                        self.write(response, to: connection)
                    }
                } else if !combined.isEmpty {
                    // Header block (and body, if Content-Length was already
                    // visible) isn't complete yet — keep accumulating.
                    self.readRequest(from: connection, buffer: combined, deadline: deadline)
                } else {
                    deadline.cancel()
                    connection.cancel()
                }
            }
        }
    }

    private func write(_ response: HTTPResponse, to connection: NWConnection) {
        connection.send(content: response.encoded(), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Routing

    private func handle(_ request: HTTPRequest) async -> HTTPResponse {
        // The one unauthenticated route: what Settings links to, so opening
        // the API in a browser shows it's running and how to call it rather
        // than a bare 401. It reveals nothing about devices or messages.
        if request.method == "GET", request.path == "/" {
            // A browser (the link in Settings) gets a readable page; scripts
            // asking for JSON get the same facts as JSON.
            if request.headers["accept"]?.contains("text/html") == true {
                return HTTPResponse(status: 200, html: Self.infoPage(host: request.headers["host"]))
            }
            return HTTPResponse(status: 200, json: [
                "service": "SwiftMesh Local API",
                "status": "running",
                "authorization": "Every other request needs the header: Authorization: Bearer <token from SwiftMesh Settings>",
                "endpoints": ["GET /status", "GET /metrics?device=<id>", "GET /contacts?device=<id>", "POST /message"]
            ])
        }

        guard let presented = request.bearerToken,
              Self.constantTimeEquals(presented, LocalAPISettingsStore.token) else {
            return HTTPResponse(status: 401, json: ["error": "unauthorized"])
        }

        switch (request.method, request.path) {
        case ("GET", "/status"):
            return HTTPResponse(status: 200, json: ["devices": statusPayload()])
        case ("GET", "/metrics"):
            return Self.metricsResponse(profileID: request.queryItems["device"],
                                        enabled: UserDefaults.standard.bool(forKey: Self.metricsPreference),
                                        context: modelContext)
        case ("GET", "/contacts"):
            return contactsPayload(for: request.queryItems["device"])
        case ("POST", "/message"):
            return await sendMessage(body: request.body)
        default:
            return HTTPResponse(status: 404, json: ["error": "not found"])
        }
    }

    /// The page a browser sees at `/`. Deliberately static: it never shows
    /// the token or anything about radios, contacts or messages, because
    /// with network access on anyone on the network can open it.
    static func infoPage(host: String?) -> String {
        // Host comes from the client, so it's only echoed back when it is a
        // plain host[:port]; anything else could inject markup into the page.
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:[]")
        let safeHost = host.flatMap { !$0.isEmpty && $0.count <= 255 && $0.allSatisfy(allowed.contains) ? $0 : nil }
        let base = "http://" + (safeHost ?? "localhost:\(LocalAPISettingsStore.port)")
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>SwiftMesh Local API</title>
        <style>
          :root { color-scheme: light dark; }
          body { font: 15px -apple-system, system-ui, sans-serif; max-width: 720px; margin: 40px auto; padding: 0 20px; line-height: 1.5; }
          h1 { font-size: 26px; margin-bottom: 4px; }
          .status { color: #1f9d55; font-weight: 600; }
          table { border-collapse: collapse; width: 100%; margin: 12px 0 20px; }
          th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid rgba(128,128,128,.3); vertical-align: top; }
          code, pre { font: 13px ui-monospace, SFMono-Regular, Menlo, monospace; }
          pre { background: rgba(128,128,128,.12); padding: 12px 14px; border-radius: 8px; overflow-x: auto; white-space: pre-wrap; }
          .note { color: gray; font-size: 13px; }
        </style></head><body>
        <h1>SwiftMesh Local API</h1>
        <p class="status">&#9679; Running at \(base)</p>
        <p>Scripts and automation tools on this Mac (and, if you turned on network access, on your network) can read status and contacts and send messages through your connected radios.</p>
        <h2>Authorization</h2>
        <p>Every request below needs this header, with the Bearer Token from SwiftMesh &rsaquo; Settings &rsaquo; Integrations &rsaquo; Local API:</p>
        <pre>Authorization: Bearer &lt;token&gt;</pre>
        <h2>Endpoints</h2>
        <table>
          <tr><th>Request</th><th>What it does</th></tr>
          <tr><td><code>GET /status</code></td><td>Connected radios and their state.</td></tr>
          <tr><td><code>GET /metrics?device=&lt;id&gt;</code></td><td>24-hour sample count and latest age in seconds when telemetry metrics sharing is enabled.</td></tr>
          <tr><td><code>GET /contacts?device=&lt;id&gt;</code></td><td>Contacts on one radio (use a radio's <code>profileID</code> from <code>/status</code>).</td></tr>
          <tr><td><code>POST /message</code></td><td>Send a direct or channel message (JSON body).</td></tr>
        </table>
        <h2>Try it</h2>
        <pre>curl -H "Authorization: Bearer &lt;token&gt;" \(base)/status</pre>
        <p>Send to channel 0 (Public):</p>
        <pre>curl -X POST -H "Authorization: Bearer &lt;token&gt;" \\
             -d '{"text": "Hello mesh", "target": {"kind": "channel", "index": 0}}' \\
             \(base)/message</pre>
        <p class="note">For a direct message use <code>{"kind": "direct", "publicKeyHex": "…"}</code> with a key from <code>/contacts</code>.</p>
        <p class="note">This page needs no token and never shows one, or anything about your radios, contacts or messages.</p>
        </body></html>
        """
    }

    /// Compares the full length of both strings regardless of where the
    /// first mismatch is, so response timing doesn't leak how many leading
    /// characters of the token a caller has guessed right. Length itself is
    /// not secret (every token is a UUID string).
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    /// No node keys, names, messages, locations or sensor values leave the store.
    static func metricsResponse(profileID: String?, enabled: Bool, context: ModelContext,
                                now: Date = .now) -> HTTPResponse {
        guard enabled else { return HTTPResponse(status: 404, json: ["error": "not found"]) }
        guard let profileID, !profileID.isEmpty else {
            return HTTPResponse(status: 400, json: ["error": "missing ?device=<profileID> query parameter"])
        }
        let cutoff = now.addingTimeInterval(-86400)
        var query = FetchDescriptor<TelemetrySample>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.timestamp >= cutoff && $0.timestamp <= now
        }, sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        do {
            let count = try context.fetchCount(query)
            var metrics: [String: Any] = ["sampleCount24h": count]
            query.fetchLimit = 1
            if let latest = try context.fetch(query).first {
                metrics["latestSampleAgeSeconds"] = Int(now.timeIntervalSince(latest.timestamp))
            }
            return HTTPResponse(status: 200, json: metrics)
        } catch {
            return HTTPResponse(status: 500, json: ["error": "metrics unavailable"])
        }
    }

    private func statusPayload() -> [[String: Any]] {
        hub.connections.map { connection in
            let profileID = connection.profileID
            let unreadCount = (try? modelContext.fetchCount(UnreadCounter.visibleIncoming(profileID: profileID))) ?? 0
            var payload: [String: Any] = [
                "profileID": profileID,
                "displayName": connection.displayName,
                "connected": connection.state == .connected,
                "unreadCount": unreadCount
            ]
            let snapshot = RadioSnapshot(connection)
            if let level = snapshot.millivolts, let date = snapshot.observedAt {
                payload["batteryMillivolts"] = level
                payload["batteryObservedAt"] = date
            }
            return payload
        }
    }

    private func contactsPayload(for profileID: String?) -> HTTPResponse {
        guard let profileID, !profileID.isEmpty else {
            return HTTPResponse(status: 400, json: ["error": "missing ?device=<profileID> query parameter"])
        }
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID })
        let contacts = (try? modelContext.fetch(descriptor)) ?? []
        let payload = contacts.map { contact -> [String: Any] in
            [
                "publicKeyHex": contact.publicKeyHex,
                "name": contact.advertisedName,
                "typeRawValue": contact.typeRawValue
            ]
        }
        return HTTPResponse(status: 200, json: ["contacts": payload])
    }

    private func sendMessage(body: Data) async -> HTTPResponse {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = json["text"] as? String, !text.isEmpty,
              let target = json["target"] as? [String: Any],
              let kind = target["kind"] as? String
        else {
            return HTTPResponse(status: 400, json: ["error": "expected { text, target: { kind: \"direct\", publicKeyHex } | { kind: \"channel\", index } }"])
        }

        let succeeded: Bool
        switch kind {
        case "direct":
            guard let publicKeyHex = target["publicKeyHex"] as? String else {
                return HTTPResponse(status: 400, json: ["error": "direct target requires publicKeyHex"])
            }
            succeeded = await DeviceHub.sendForegroundDirectMessage(text: text, toPublicKeyHex: publicKeyHex)
        case "channel":
            guard let index = target["index"] as? Int, (0...255).contains(index) else {
                return HTTPResponse(status: 400, json: ["error": "channel target requires an integer index 0-255"])
            }
            succeeded = await DeviceHub.sendForegroundChannelMessage(text: text, channelIndex: UInt8(index))
        default:
            return HTTPResponse(status: 400, json: ["error": "target.kind must be \"direct\" or \"channel\""])
        }

        return HTTPResponse(status: succeeded ? 200 : 502, json: ["sent": succeeded])
    }
}

// MARK: - Minimal HTTP/1.1 parsing

struct HTTPRequest {
    let method: String
    let path: String
    let queryItems: [String: String]
    let headers: [String: String]
    let body: Data

    var bearerToken: String? {
        guard let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") else { return nil }
        return String(auth.dropFirst("bearer ".count))
    }
}

enum HTTPRequestParser {
    static func parse(_ data: Data) -> HTTPRequest? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let headerText = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let fullPath = String(parts[1])
        let pathComponents = fullPath.split(separator: "?", maxSplits: 1)
        let path = String(pathComponents.first ?? "")
        let queryItems = pathComponents.count > 1 ? parseQuery(String(pathComponents[1])) : [:]

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let bodyStart = headerEnd.upperBound
        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        let availableBody = data.count - bodyStart
        guard availableBody >= contentLength else { return nil } // body still arriving
        let body = contentLength > 0 ? data.subdata(in: bodyStart..<(bodyStart + contentLength)) : Data()

        return HTTPRequest(method: method, path: path, queryItems: queryItems, headers: headers, body: body)
    }

    private static func parseQuery(_ query: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let keyValue = pair.split(separator: "=", maxSplits: 1)
            guard let key = keyValue.first else { continue }
            let value = keyValue.count > 1 ? keyValue[1] : ""
            result[String(key).removingPercentEncoding ?? String(key)] = String(value).removingPercentEncoding ?? String(value)
        }
        return result
    }
}

struct HTTPResponse {
    let status: Int
    let body: Data

    let contentType: String

    init(status: Int, json: [String: Any]) {
        self.status = status
        self.body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        self.contentType = "application/json"
    }

    init(status: Int, html: String) {
        self.status = status
        self.body = Data(html.utf8)
        self.contentType = "text/html; charset=utf-8"
    }

    func encoded() -> Data {
        let statusText = HTTPResponse.reasonPhrase(for: status)
        var head = "HTTP/1.1 \(status) \(statusText)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    private static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 500: "Internal Server Error"
        case 502: "Bad Gateway"
        default: "Error"
        }
    }
}
#endif
