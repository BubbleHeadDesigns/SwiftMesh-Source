//
//  LinkSafety.swift
//  SwiftMesh
//
//  On-device warnings for links in messages. There's no offline malware
//  database to ship, and checking each link with an online service would
//  tell that service what's being said on the mesh, so this looks for the
//  usual phishing and malware tricks instead, plus a list of domains the
//  user has blocked (Settings › Link Safety). A blocked or suspicious link
//  is never fetched for a preview, gets a warning under the message, and
//  asks before opening.
//

import Foundation

enum LinkSafety {
    static let blockedDomainsKey = "linkSafetyBlockedDomains"

    enum Concern: Hashable {
        case blockedDomain(String)
        case lookalikeDomain
        case ipAddressHost
        case hiddenCredentials
        case shortener
        case unencrypted
        case unusualPort
        case riskyDownload(String)

        var explanation: String {
            switch self {
            case let .blockedDomain(domain): String(localized: "\(domain) is on your blocked list")
            case .lookalikeDomain: String(localized: "The address uses look-alike characters (punycode)")
            case .ipAddressHost: String(localized: "The address is a bare IP number, not a name")
            case .hiddenCredentials: String(localized: "Text before an @ hides the real site")
            case .shortener: String(localized: "A link shortener hides where it goes")
            case .unencrypted: String(localized: "Not encrypted (http)")
            case .unusualPort: String(localized: "Uses an unusual port")
            case let .riskyDownload(ext): String(localized: "Downloads a .\(ext) file")
            }
        }

        /// Blocked domains are a hard stop; everything else is a caution.
        var isBlock: Bool {
            if case .blockedDomain = self { return true }
            return false
        }
    }

    static let shortenerHosts: Set<String> = [
        "bit.ly", "tinyurl.com", "t.co", "goo.gl", "is.gd", "ow.ly", "buff.ly", "cutt.ly",
        "rebrand.ly", "shorturl.at", "tiny.cc", "rb.gy", "t.ly", "v.gd", "s.id", "lnkd.in",
    ]

    static let riskyExtensions: Set<String> = [
        "apk", "exe", "msi", "scr", "bat", "cmd", "ps1", "vbs", "jar", "dmg", "pkg", "ipa", "mobileconfig",
    ]

    static func blockedDomains(in defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: blockedDomainsKey) ?? []
    }

    static func setBlockedDomains(_ domains: [String], in defaults: UserDefaults = .standard) {
        defaults.set(domains, forKey: blockedDomainsKey)
    }

    /// Normalizes what someone types or pastes ("https://Evil.example/x")
    /// to a bare lowercase domain ("evil.example").
    static func normalizedDomain(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: value), let host = url.host { value = host }
        if value.hasPrefix("www.") { value.removeFirst(4) }
        while value.hasSuffix(".") { value.removeLast() }
        return value.contains(".") && !value.contains("/") && !value.contains(" ") ? value : nil
    }

    static func concerns(for url: URL, blockedDomains: [String]) -> [Concern] {
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https", let host = url.host?.lowercased(), !host.isEmpty else { return [] }
        var found: [Concern] = []
        if let blocked = blockedDomains.first(where: { host == $0 || host.hasSuffix("." + $0) }) {
            found.append(.blockedDomain(blocked))
        }
        if host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") }) {
            found.append(.lookalikeDomain)
        }
        if host.contains(":") || host.split(separator: ".").allSatisfy({ Int($0) != nil }) {
            found.append(.ipAddressHost)
        }
        if url.user != nil || url.password != nil {
            found.append(.hiddenCredentials)
        }
        let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if shortenerHosts.contains(bareHost) {
            found.append(.shortener)
        }
        if scheme == "http" {
            found.append(.unencrypted)
        }
        if let port = url.port, port != 80, port != 443 {
            found.append(.unusualPort)
        }
        let ext = url.pathExtension.lowercased()
        if riskyExtensions.contains(ext) {
            found.append(.riskyDownload(ext))
        }
        return found
    }

    static func concerns(for url: URL, defaults: UserDefaults = .standard) -> [Concern] {
        concerns(for: url, blockedDomains: blockedDomains(in: defaults))
    }
}
