//
//  HTTPRequestParserTests.swift
//  SwiftMeshTests
//
//  LocalAPIServer (and its HTTPRequestParser/HTTPResponse) is macOS-only —
//  see its own doc comment for why — so these tests only compile/run there.
//

#if os(macOS)
import Testing
import Foundation
@testable import SwiftMesh

@Suite("HTTPRequestParser")
struct HTTPRequestParserTests {
    @Test("parses method, path, headers, and an empty body with no Content-Length")
    func parsesSimpleGET() {
        let raw = "GET /status HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer abc123\r\n\r\n"
        let request = HTTPRequestParser.parse(Data(raw.utf8))
        #expect(request?.method == "GET")
        #expect(request?.path == "/status")
        #expect(request?.headers["authorization"] == "Bearer abc123")
        #expect(request?.body.isEmpty == true)
    }

    @Test("header keys are matched case-insensitively via lowercasing")
    func headerLookupIsCaseInsensitive() {
        let raw = "GET /status HTTP/1.1\r\nAUTHORIZATION: Bearer xyz\r\n\r\n"
        let request = HTTPRequestParser.parse(Data(raw.utf8))
        #expect(request?.headers["authorization"] == "Bearer xyz")
    }

    @Test("bearerToken strips the \"Bearer \" prefix")
    func bearerTokenExtraction() {
        let raw = "GET /status HTTP/1.1\r\nAuthorization: Bearer my-token-value\r\n\r\n"
        let request = HTTPRequestParser.parse(Data(raw.utf8))
        #expect(request?.bearerToken == "my-token-value")
    }

    @Test("a missing Authorization header gives a nil bearerToken")
    func bearerTokenMissing() {
        let raw = "GET /status HTTP/1.1\r\n\r\n"
        let request = HTTPRequestParser.parse(Data(raw.utf8))
        #expect(request?.bearerToken == nil)
    }

    @Test("splits query items off the path and percent-decodes them")
    func parsesQueryItems() {
        let raw = "GET /contacts?device=ble%3A9F2A HTTP/1.1\r\n\r\n"
        let request = HTTPRequestParser.parse(Data(raw.utf8))
        #expect(request?.path == "/contacts")
        #expect(request?.queryItems["device"] == "ble:9F2A")
    }

    @Test("reads exactly Content-Length bytes as the body, using UTF-8")
    func parsesBodyByContentLength() {
        let body = "{\"text\":\"hi\"}"
        let raw = "POST /message HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let request = HTTPRequestParser.parse(Data(raw.utf8))
        #expect(request?.method == "POST")
        #expect(request.flatMap { String(data: $0.body, encoding: .utf8) } == body)
    }

    @Test("returns nil when the body hasn't fully arrived yet for its declared Content-Length")
    func returnsNilForIncompleteBody() {
        let raw = "POST /message HTTP/1.1\r\nContent-Length: 100\r\n\r\n{\"text\":\"hi\"}"
        #expect(HTTPRequestParser.parse(Data(raw.utf8)) == nil)
    }

    @Test("returns nil when the header block hasn't fully arrived yet")
    func returnsNilForIncompleteHeaders() {
        let raw = "GET /status HTTP/1.1\r\nHost: localhost"
        #expect(HTTPRequestParser.parse(Data(raw.utf8)) == nil)
    }

    @Test("returns nil for a malformed request line")
    func returnsNilForMalformedRequestLine() {
        let raw = "NOTAREQUESTLINE\r\n\r\n"
        #expect(HTTPRequestParser.parse(Data(raw.utf8)) == nil)
    }
}

@Suite("HTTPResponse encoding")
struct HTTPResponseTests {
    @Test("encodes a status line, JSON content type, and matching Content-Length")
    func encodesStatusLineAndHeaders() {
        let response = HTTPResponse(status: 200, json: ["ok": true])
        let encoded = String(data: response.encoded(), encoding: .utf8) ?? ""
        #expect(encoded.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(encoded.contains("Content-Type: application/json\r\n"))
        #expect(encoded.contains("Content-Length: \(response.body.count)\r\n"))
    }

    @Test("body is valid JSON matching the input dictionary")
    func bodyIsValidJSON() throws {
        let response = HTTPResponse(status: 200, json: ["sent": true, "profileID": "ble:ABC"])
        let decoded = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        #expect(decoded?["sent"] as? Bool == true)
        #expect(decoded?["profileID"] as? String == "ble:ABC")
    }

    @Test("uses the right reason phrase for common status codes")
    func reasonPhrases() {
        let unauthorized = String(data: HTTPResponse(status: 401, json: [:]).encoded(), encoding: .utf8) ?? ""
        let notFound = String(data: HTTPResponse(status: 404, json: [:]).encoded(), encoding: .utf8) ?? ""
        #expect(unauthorized.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        #expect(notFound.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
    }
}
#endif
