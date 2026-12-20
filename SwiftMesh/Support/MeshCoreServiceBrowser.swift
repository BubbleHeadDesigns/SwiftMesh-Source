//
//  MeshCoreServiceBrowser.swift
//  SwiftMesh
//
//  Finds Wi-Fi companions on the local network. Firmware v1.19 (PR #3770,
//  ESP32 builds with ENABLE_ESP_MDNS, e.g. Heltec V4) advertises
//  `_meshcore._tcp` with TXT keys node-name, firmware-version,
//  protocol-version, build-date and build-time; its host name is
//  `meshcore_<node name>.local`. Each service is resolved to a host and
//  port with DNSServiceResolve, which asks mDNS and never connects to the
//  node (a TCP probe could take the companion's one client slot).
//

import Foundation
import Network
import dnssd

struct DiscoveredCompanion: Identifiable, Equatable {
    /// The Bonjour service instance name.
    let serviceName: String
    let nodeName: String?
    let firmwareVersion: String?
    var host: String?
    var port: UInt16?

    var id: String { serviceName }
    var displayName: String { nodeName ?? serviceName }

    init(serviceName: String, txt: [String: String]) {
        self.serviceName = serviceName
        nodeName = txt["node-name"].flatMap { $0.isEmpty ? nil : $0 }
        firmwareVersion = txt["firmware-version"].flatMap { $0.isEmpty ? nil : $0 }
    }
}

@MainActor
@Observable
final class MeshCoreServiceBrowser {
    static let serviceType = "_meshcore._tcp"

    private(set) var companions: [DiscoveredCompanion] = []
    private(set) var isBrowsing = false
    private(set) var failure: String?
    private var browser: NWBrowser?
    private var resolvers: [String: any CompanionResolving] = [:]
    private let makeResolver: () -> any CompanionResolving
    private var retryTask: Task<Void, Never>?

    init(makeResolver: @escaping () -> any CompanionResolving = { ServiceResolver() }) {
        self.makeResolver = makeResolver
    }

    func start() {
        guard browser == nil else { return }
        failure = nil
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: "local."), using: .tcp)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: self?.isBrowsing = true
                case let .failed(error):
                    self?.isBrowsing = false
                    self?.failure = error.localizedDescription
                case let .waiting(error):
                    // Local network permission not granted yet, or no Wi-Fi.
                    self?.failure = error.localizedDescription
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            let found: [(String, [String: String])] = results.compactMap { result in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                var txt: [String: String] = [:]
                if case let .bonjour(record) = result.metadata {
                    txt = record.dictionary
                }
                return (name, txt)
            }
            Task { @MainActor [weak browser] in
                guard let self, let browser, self.browser === browser else { return }
                self.update(found)
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        retryTask?.cancel()
        retryTask = nil
        companions.removeAll()
        browser?.cancel()
        browser = nil
        isBrowsing = false
        resolvers.values.forEach { $0.cancel() }
        resolvers.removeAll()
    }

    func update(_ found: [(String, [String: String])]) {
        let byName = Dictionary(found, uniquingKeysWith: { first, _ in first })
        for name in Array(resolvers.keys) where byName[name] == nil {
            resolvers.removeValue(forKey: name)?.cancel()
        }
        let previous = Dictionary(uniqueKeysWithValues: companions.map { ($0.serviceName, $0) })
        companions = byName.map { name, txt in
            var companion = DiscoveredCompanion(serviceName: name, txt: txt)
            companion.host = previous[name]?.host
            companion.port = previous[name]?.port
            return companion
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        resolveMissingCompanions()
    }

    private func resolveMissingCompanions() {
        for companion in companions where companion.host == nil && resolvers[companion.serviceName] == nil {
            let name = companion.serviceName
            let resolver = makeResolver()
            resolvers[name] = resolver
            resolver.start(name: name, type: Self.serviceType) { [weak self, weak resolver] endpoint in
                guard let self, let resolver, self.resolvers[name] === resolver else { return }
                self.resolvers[name] = nil
                guard let (host, port) = endpoint else {
                    self.scheduleRetry()
                    return
                }
                guard let index = self.companions.firstIndex(where: { $0.serviceName == name }) else { return }
                self.companions[index].host = host
                self.companions[index].port = port
            }
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.retryTask = nil
            self?.resolveMissingCompanions()
        }
    }
}

@MainActor
protocol CompanionResolving: AnyObject {
    func start(name: String, type: String, completion: @escaping ((String, UInt16)?) -> Void)
    func cancel()
}

/// One DNSServiceResolve call, delivering on the main queue.
@MainActor
private final class ServiceResolver: CompanionResolving {
    private var ref: DNSServiceRef?
    private var completion: (((String, UInt16)?) -> Void)?

    func start(name: String, type: String, completion: @escaping ((String, UInt16)?) -> Void) {
        self.completion = completion
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: DNSServiceResolveReply = { _, _, _, errorCode, _, hostTarget, port, _, _, context in
            guard let context else { return }
            let resolver = Unmanaged<ServiceResolver>.fromOpaque(context).takeUnretainedValue()
            let endpoint: (String, UInt16)?
            if errorCode == kDNSServiceErr_NoError, let hostTarget {
                var host = String(cString: hostTarget)
                if host.hasSuffix(".") { host.removeLast() }
                endpoint = (host, UInt16(bigEndian: port))
            } else {
                endpoint = nil
            }
            MainActor.assumeIsolated { resolver.finish(endpoint) }
        }
        var newRef: DNSServiceRef?
        guard DNSServiceResolve(&newRef, 0, 0, name, type, "local.", callback, context) == kDNSServiceErr_NoError,
              let newRef else {
            finish(nil)
            return
        }
        ref = newRef
        if DNSServiceSetDispatchQueue(newRef, .main) != kDNSServiceErr_NoError { finish(nil) }
    }

    private func finish(_ endpoint: (String, UInt16)?) {
        let callback = completion
        cancel()
        callback?(endpoint)
    }

    func cancel() {
        completion = nil
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
    }
}
