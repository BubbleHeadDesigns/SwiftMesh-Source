//
//  LinkPreviewFetcherTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("LinkPreviewFetcher URL policy")
struct LinkPreviewFetcherTests {
    private func safe(_ string: String) -> Bool {
        guard let url = URL(string: string) else { return false }
        return LinkPreviewFetcher.isSafePublicURL(url)
    }

    @Test("public HTTPS hosts are allowed")
    func publicHTTPS() {
        #expect(safe("https://example.com/page"))
        #expect(safe("https://8.8.8.8/"))
        #expect(safe("https://[2001:4860:4860::8888]/"))
    }

    @Test("plain HTTP and other schemes are refused")
    func schemes() {
        #expect(!safe("http://example.com/"))
        #expect(!safe("ftp://example.com/"))
        #expect(!safe("file:///etc/passwd"))
    }

    @Test("private, loopback, link-local and CGNAT IPv4 literals are refused")
    func privateIPv4() {
        for host in ["127.0.0.1", "10.0.0.5", "172.16.4.4", "172.31.255.255", "192.168.1.1",
                     "169.254.169.254", "100.64.0.1", "0.0.0.0", "224.0.0.1"] {
            #expect(!safe("https://\(host)/"), "expected \(host) to be refused")
        }
        #expect(safe("https://172.32.0.1/"))
    }

    @Test("non-global IPv6 literals are refused")
    func privateIPv6() {
        for host in ["[::1]", "[fe80::1]", "[fd00::1]", "[::ffff:192.168.1.1]", "[::]"] {
            #expect(!safe("https://\(host)/"), "expected \(host) to be refused")
        }
    }

    @Test("local-only hostnames are refused")
    func localNames() {
        for host in ["localhost", "router", "printer.local", "nas.lan", "box.home.arpa", "svc.internal"] {
            #expect(!safe("https://\(host)/"), "expected \(host) to be refused")
        }
    }

    @Test("credentials in the URL and non-default ports are refused")
    func credentialsAndPorts() {
        #expect(!safe("https://user:pass@example.com/"))
        #expect(!safe("https://example.com:8443/"))
        #expect(safe("https://example.com:443/"))
    }
}
