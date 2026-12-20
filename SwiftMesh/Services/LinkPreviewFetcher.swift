//
//  LinkPreviewFetcher.swift
//  SwiftMesh
//
//  Best-effort link previews: finds the first URL in a message, fetches its
//  `<title>` and `og:image` locally (never sent over the mesh; a plain HTTPS
//  fetch by the viewing device only). A link straight to an image file is
//  shown inline without a page fetch, since the URL itself is the image.
//  Failures are silent; a message without a preview just shows as text.
//
//  Fetching a URL someone else chose is a privacy and network-exposure
//  decision, so:
//  - Received messages are only previewed when the user opts in
//    (`loadsReceivedPreviewsKey`); otherwise anyone posting a link on a
//    public channel would learn every listener's IP address and online time.
//  - HTTPS only, to public hosts only: loopback, private, link-local, CGNAT
//    and unique-local IP literals, and local-only names (localhost, *.local,
//    single-label hosts), are refused, and every redirect is re-checked, so
//    a message can't make the reader's device probe their own LAN. A public
//    hostname that resolves to a private address (DNS rebinding) isn't
//    caught here; that residual risk is why received-message previews are
//    opt-in at all.
//  - An ephemeral session (no cookies, no cache, no credentials) and hard
//    byte caps on both the page and the preview image.
//

import Foundation

struct LinkPreview: Sendable {
    let url: URL
    let title: String?
    let imageURL: URL?
}

enum LinkPreviewFetcher {
    static let loadsReceivedPreviewsKey = "loadLinkPreviewsForReceivedMessages"

    private static let maxPageBytes = 200_000
    static let maxImageBytes = 3_000_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func firstURL(in text: String) -> URL? {
        guard let detector = linkDetector else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = detector.firstMatch(in: text, range: range), let url = match.url else { return nil }
        return url
    }

    static func fetch(_ url: URL) async -> LinkPreview? {
        guard isSafePublicURL(url) else { return nil }
        if isDirectImageURL(url) {
            return LinkPreview(url: url, title: nil, imageURL: url)
        }
        guard let data = await boundedGET(url, maxBytes: maxPageBytes, acceptHTMLOnly: true) else { return nil }
        // Lossy decode: the byte cap can land mid-character.
        let html = String(decoding: data, as: UTF8.self)

        let title = firstCapture(of: #"<title[^>]*>([^<]{1,200})</title>"#, in: html)
            ?? firstCapture(of: #"property=["']og:title["'][^>]*content=["']([^"']{1,200})["']"#, in: html)
        let imageURLString = firstCapture(of: #"property=["']og:image["'][^>]*content=["']([^"']{1,500})["']"#, in: html)
        let imageURL = imageURLString
            .flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
            .flatMap { isSafePublicURL($0) ? $0 : nil }

        guard title != nil || imageURL != nil else { return nil }
        return LinkPreview(url: url, title: title?.trimmingCharacters(in: .whitespacesAndNewlines), imageURL: imageURL)
    }

    /// Preview image bytes, with the same URL rules and a hard size cap.
    static func fetchImageData(_ url: URL) async -> Data? {
        guard isSafePublicURL(url) else { return nil }
        return await boundedGET(url, maxBytes: maxImageBytes, acceptHTMLOnly: false)
    }

    /// Streams the body and stops at `maxBytes`, rather than buffering an
    /// arbitrarily large response first and truncating afterwards.
    private static func boundedGET(_ url: URL, maxBytes: Int, acceptHTMLOnly: Bool) async -> Data? {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200
        else { return nil }
        if acceptHTMLOnly, let type = http.mimeType, !type.contains("html") { return nil }
        if http.expectedContentLength > Int64(maxBytes) && !acceptHTMLOnly { return nil }
        var data = Data()
        data.reserveCapacity(min(maxBytes, 64_000))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes {
                    // A page is still useful truncated (title and og tags
                    // are near the top); a truncated image is not.
                    return acceptHTMLOnly ? data : nil
                }
            }
        } catch {
            return nil
        }
        return data
    }

    // MARK: - URL policy

    static func isSafePublicURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil
        else { return false }
        if let port = url.port, port != 443 { return false }
        if let octets = ipv4Octets(host) { return isPublicIPv4(octets) }
        if host.contains(":") || host.hasPrefix("[") { return isPublicIPv6(host) }
        let localSuffixes = [".local", ".localhost", ".internal", ".lan", ".home.arpa", ".intranet", ".corp"]
        if host == "localhost" || localSuffixes.contains(where: host.hasSuffix) { return false }
        // Single-label names ("router", "nas") resolve via the local search
        // domain, i.e. to something on the reader's own network.
        return host.contains(".")
    }

    private static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return octets
    }

    private static func isPublicIPv4(_ o: [Int]) -> Bool {
        switch (o[0], o[1]) {
        case (0, _), (10, _), (127, _): return false
        case (100, 64...127): return false          // CGNAT
        case (169, 254): return false               // link-local
        case (172, 16...31): return false
        case (192, 168): return false
        case (192, 0) where o[2] == 0: return false // IETF protocol assignments
        case (198, 18...19): return false           // benchmarking
        case (224...255, _): return false           // multicast / reserved
        default: return true
        }
    }

    /// Any IPv6 literal that isn't plainly global unicast (2000::/3) is
    /// refused: loopback, unspecified, link-local, unique-local, and
    /// IPv4-mapped forms that could smuggle a private IPv4 address.
    private static func isPublicIPv6(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard let first = bare.split(separator: ":", omittingEmptySubsequences: true).first,
              let value = UInt16(first, radix: 16)
        else { return false }
        return (value & 0xE000) == 0x2000 && !bare.contains(".")
    }

    /// A link straight to a raster image file has no HTML `<meta>` tags to
    /// scrape: the URL itself is the preview image, so only the path
    /// extension is checked.
    private static let directImageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "bmp"]

    private static func isDirectImageURL(_ url: URL) -> Bool {
        directImageExtensions.contains(url.pathExtension.lowercased())
    }

    private static func firstCapture(of pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let group = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[group])
    }
}

/// Re-applies the URL policy to every redirect hop, so a public URL can't
/// bounce the fetch onto a LAN address or plain HTTP. (URLSession already
/// caps the length of a redirect chain.) Stateless, so trivially Sendable.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, LinkPreviewFetcher.isSafePublicURL(url) else { return nil }
        return request
    }
}
