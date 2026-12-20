//
//  RepeaterResolverTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("AdvertRecord")
struct AdvertRecordTests {
    private func payload(key: UInt8 = 0xAB, flags: UInt8, lat: Int32? = nil, lon: Int32? = nil, name: String? = nil) -> Data {
        var data = Data(repeating: key, count: 32)
        data.append(Data(repeating: 0, count: 4 + 64))
        data.append(flags)
        if let lat, let lon {
            withUnsafeBytes(of: lat.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: lon.littleEndian) { data.append(contentsOf: $0) }
        }
        if let name { data.append(contentsOf: Array(name.utf8)) }
        return data
    }

    @Test("repeater advert with position and name decodes")
    func fullAdvert() throws {
        let record = try #require(AdvertRecord(payload: payload(flags: 0x80 | 0x10 | 0x02, lat: 35_690_500, lon: -84_000_400, name: "Turner Mtn")))
        #expect(record.publicKeyHex == String(repeating: "ab", count: 32))
        #expect(record.typeRawValue == ContactType.repeater.rawValue)
        #expect(record.name == "Turner Mtn")
        #expect(abs((record.latitude ?? 0) - 35.6905) < 0.000001)
        #expect(abs((record.longitude ?? 0) + 84.0004) < 0.000001)
    }

    @Test("advert without location or name, and a truncated one")
    func partialAdverts() throws {
        let bare = try #require(AdvertRecord(payload: payload(flags: 0x01)))
        #expect(bare.name == nil && bare.latitude == nil && bare.typeRawValue == 1)
        #expect(AdvertRecord(payload: Data(repeating: 1, count: 50)) == nil)
    }

    @Test("feature fields are skipped before the name")
    func featureFields() throws {
        var data = payload(flags: 0x80 | 0x20 | 0x03)
        data.append(contentsOf: [0x01, 0x02])
        data.append(contentsOf: Array("Room 1".utf8))
        let record = try #require(AdvertRecord(payload: data))
        #expect(record.name == "Room 1")
        #expect(record.typeRawValue == ContactType.room.rawValue)
    }
}

@Suite("HeardNodeDirectory")
@MainActor
struct HeardNodeDirectoryTests {
    private func advert(name: String?, lat: Double? = nil) -> AdvertRecord {
        var data = Data(repeating: 0xCD, count: 32)
        data.append(Data(repeating: 0, count: 68))
        var flags: UInt8 = 0x02
        if name != nil { flags |= 0x80 }
        if lat != nil { flags |= 0x10 }
        data.append(flags)
        if let lat {
            withUnsafeBytes(of: Int32(lat * 1_000_000).littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(-84_000_000).littleEndian) { data.append(contentsOf: $0) }
        }
        if let name { data.append(contentsOf: Array(name.utf8)) }
        return AdvertRecord(payload: data)!
    }

    @Test("nameless adverts update an entry but don't create one")
    func recording() throws {
        let directory = HeardNodeDirectory(fileURL: nil)
        directory.record(advert(name: nil))
        #expect(directory.entries.isEmpty)

        directory.record(advert(name: "Hill"), at: Date(timeIntervalSince1970: 100))
        directory.record(advert(name: nil, lat: 35.5), at: Date(timeIntervalSince1970: 200))
        let entry = try #require(directory.entry(forKeyHex: String(repeating: "cd", count: 32)))
        #expect(entry.name == "Hill")
        #expect(entry.latitude == 35.5)
        #expect(entry.lastHeard == Date(timeIntervalSince1970: 200))
        #expect(directory.revision == 2)
    }

    @Test("an advert's shortest path is kept for its copies; a later advert replaces it")
    func hopCounts() throws {
        let directory = HeardNodeDirectory(fileURL: nil)
        let key = String(repeating: "cd", count: 32)
        directory.record(advert(name: "Hill"), hopCount: 4, at: Date(timeIntervalSince1970: 1000))
        directory.record(advert(name: "Hill"), hopCount: 2, at: Date(timeIntervalSince1970: 1003))
        directory.record(advert(name: "Hill"), hopCount: 6, at: Date(timeIntervalSince1970: 1005))
        #expect(try #require(directory.entry(forKeyHex: key)).hopCount == 2)

        directory.record(advert(name: "Hill"), hopCount: 5, at: Date(timeIntervalSince1970: 5000))
        #expect(try #require(directory.entry(forKeyHex: key)).hopCount == 5)
    }
}

@Suite("RepeaterResolver")
struct RepeaterResolverTests {
    private func candidate(_ key: String, _ name: String, type: ContactType = .repeater,
                           lat: Double? = nil, lon: Double? = nil, heard: TimeInterval = 0) -> RepeaterResolver.Candidate {
        RepeaterResolver.Candidate(keyHex: key, name: name, typeRawValue: type.rawValue,
                                   latitude: lat, longitude: lon, lastHeard: Date(timeIntervalSince1970: heard))
    }

    @Test("a unique relay match is certain; an unmatched prefix stays hex")
    func uniqueAndUnknown() {
        let index = RepeaterResolver.Index([candidate("ab1234", "Alpha")])
        let hops = RepeaterResolver.resolve(["ab", "ff"], in: index, receiver: nil)
        #expect(hops.map(\.label) == ["Alpha (ab)", "ff"])
        #expect(hops[0].isCertain)
    }

    @Test("companions and sensors never take a hop")
    func relaysOnly() {
        let index = RepeaterResolver.Index([
            candidate("ab0001", "Phone", type: .chat),
            candidate("ab0002", "Repeater"),
        ])
        let hop = RepeaterResolver.resolve(["ab"], in: index, receiver: nil)[0]
        #expect(hop.name == "Repeater")
        #expect(hop.isCertain)
    }

    @Test("among several matches the one nearest the next hop wins, walking back from the receiver")
    func proximityChain() {
        // Receiver at 35.0. Last hop "bb" has one match near the receiver;
        // the earlier hop "aa" matches one node near that and one far away.
        let index = RepeaterResolver.Index([
            candidate("bb01", "Near Receiver", lat: 35.05, lon: -84.0),
            candidate("aa01", "Far Away", lat: 40.0, lon: -80.0, heard: 999),
            candidate("aa02", "Next Door", lat: 35.10, lon: -84.0),
        ])
        let hops = RepeaterResolver.resolve(["aa", "bb"], in: index, receiver: (35.0, -84.0))
        #expect(hops.map(\.name) == ["Next Door", "Near Receiver"])
        #expect(hops[0].label == "Next Door? (aa)")
        #expect(hops[1].isCertain)
    }

    @Test("without positions the most recently heard wins")
    func recencyFallback() {
        let index = RepeaterResolver.Index([
            candidate("cc01", "Old", heard: 100),
            candidate("cc02", "Recent", heard: 500),
        ])
        #expect(RepeaterResolver.resolve(["cc"], in: index, receiver: nil)[0].name == "Recent")
    }

    @Test("two-byte prefixes narrow the match")
    func twoBytePrefix() {
        let index = RepeaterResolver.Index([
            candidate("dd11aa", "One"),
            candidate("dd22aa", "Two"),
        ])
        let hop = RepeaterResolver.resolve(["dd22"], in: index, receiver: nil)[0]
        #expect(hop.name == "Two" && hop.isCertain)
    }
}
