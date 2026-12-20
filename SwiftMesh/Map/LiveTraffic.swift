//
//  LiveTraffic.swift
//  SwiftMesh
//
//  Turns recently received packets into map segments for the live traffic
//  overlay. A flood packet's path lists the repeaters it went through, each
//  by a short public-key prefix, so like TraceRoute each hop is placed at the
//  one located contact whose key starts with that prefix and skipped when
//  none or several match. The path ends at the connected node, which heard
//  it. Adverts also start at the advertising node, whose full key the packet
//  carries. Direct-routed packets are left out: their path is the route
//  still ahead of them, not the one they took.
//

import Foundation
import MeshCore
import SwiftUI

enum LiveTraffic {
    /// How long packets are kept, for when lines don't fade.
    static let retention: TimeInterval = 30 * 60
    /// With fading on, how long a line takes to fade from full to gone.
    static let fadeDuration: TimeInterval = 5

    struct Packet: Sendable {
        let receivedAt: Date
        let data: ParsedRxLogData
        /// Batched observers can reach the map a second after reception.
        var publishedAt: Date?
        var replayStart: Date { publishedAt ?? receivedAt }
    }

    enum Kind: String, CaseIterable, Sendable {
        case message
        case advert
        case other

        init(_ payloadType: PayloadType) {
            switch payloadType {
            case .textMessage, .groupText, .groupData: self = .message
            case .advert: self = .advert
            default: self = .other
            }
        }

        var color: Color {
            switch self {
            case .message: .blue
            case .advert: .purple
            case .other: .orange
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .message: "Messages"
            case .advert: "Adverts"
            case .other: "Other"
            }
        }
    }

    struct Segment: Equatable {
        let start: TraceRoute.Point
        let end: TraceRoute.Point
        let kind: Kind
        /// 1 for a packet heard just now; with fading on, falling to 0 over
        /// `fadeDuration`.
        var opacity: Double
    }

    /// Path hops of `data`, each the key-prefix bytes of one repeater.
    static func hops(of data: ParsedRxLogData) -> [Data] {
        let size = decodePathLen(data.pathLength)?.hashSize ?? 1
        guard size > 0 else { return [] }
        return stride(from: 0, to: data.pathNodes.count - size + 1, by: size).map {
            Data(data.pathNodes[$0..<$0 + size])
        }
    }

    /// - Parameters:
    ///   - receiver: The connected node's position, where every path ends.
    ///   - fadeAfter: Seconds over which a line fades out and is dropped, or
    ///     nil to keep lines at full strength for `retention`.
    ///   - locate: Position of the single located contact whose public key
    ///     starts with the given bytes, or nil.
    static func segments(
        packets: [Packet],
        now: Date,
        receiver: TraceRoute.Point?,
        fadeAfter: TimeInterval? = fadeDuration,
        locate: (Data) -> TraceRoute.Point?
    ) -> [Segment] {
        let routes = flights(packets: packets, after: .distantPast, receiver: receiver, locate: locate)
        return segments(routes, now: now, fadeAfter: fadeAfter)
    }

    private static func segments(_ routes: [Flight], now: Date, fadeAfter: TimeInterval?) -> [Segment] {
        // Several packets often take the same hop; keep the newest of each.
        var newest: [String: Segment] = [:]
        var order: [String] = []
        for route in routes {
            let age = now.timeIntervalSince(route.receivedAt)
            guard age >= 0, age <= (fadeAfter ?? retention) else { continue }
            // Rounded so the overlay only redraws as a line visibly fades.
            let opacity = fadeAfter.map { ((1 - age / $0) * 10).rounded() / 10 } ?? 1
            guard opacity > 0 else { continue }
            let points = route.points
            let kind = route.kind
            for (start, end) in zip(points, points.dropFirst()) where start != end {
                let key = "\(start.latitude),\(start.longitude)>\(end.latitude),\(end.longitude)|\(kind.rawValue)"
                if let existing = newest[key], existing.opacity >= opacity { continue }
                if newest[key] == nil { order.append(key) }
                newest[key] = Segment(start: start, end: end, kind: kind, opacity: opacity)
            }
        }
        return order.compactMap { newest[$0] }
    }

    nonisolated static let hopDuration: TimeInterval = 0.8
    nonisolated static let arrivalFade: TimeInterval = 0.4

    struct Display {
        var segments: [Segment] = []
        var flights: [Flight] = []
        var nextRefresh: Date?

        private mutating func refresh(at date: Date) {
            nextRefresh = min(nextRefresh ?? date, date)
        }

        /// The moving trail owns the entire route until arrival. Only
        /// retained history or Reduce Motion needs a MapKit polyline.
        mutating func add(packets: [Packet], now: Date, receiver: TraceRoute.Point?,
                          fade: Bool, reduceMotion: Bool, observer: Bool = false,
                          locate: (Data) -> TraceRoute.Point?) {
            // Skip old traffic before resolving relay positions. Each path
            // byte can add at most one hop, plus the advert origin.
            let candidates = fade ? packets.filter { packet in
                let longest = Double(packet.data.pathNodes.count + 1) * hopDuration + arrivalFade
                if reduceMotion { return now.timeIntervalSince(packet.receivedAt) < fadeDuration }
                return now.timeIntervalSince(packet.replayStart) < longest
            } : packets
            let routes = LiveTraffic.flights(packets: candidates, after: now.addingTimeInterval(-retention),
                                             receiver: receiver, locate: locate)
            var stationary: [Flight] = []
            for route in routes {
                let age = now.timeIntervalSince(route.receivedAt)
                guard age >= 0 else { continue }
                let arrival = route.replayStart.addingTimeInterval(route.duration)
                if !reduceMotion {
                    let end = fade ? arrival.addingTimeInterval(arrivalFade) : arrival
                    if now < end {
                        flights.append(route)
                        refresh(at: end)
                        continue
                    }
                    if fade { continue }
                }
                if fade {
                    guard age < fadeDuration else { continue }
                    refresh(at: now.addingTimeInterval(0.5))
                } else {
                    refresh(at: route.receivedAt.addingTimeInterval(retention))
                }
                stationary.append(route)
            }
            let lines = LiveTraffic.segments(stationary, now: now, fadeAfter: fade ? fadeDuration : nil)
            for var line in lines {
                if observer { line.opacity = (line.opacity * 0.55 * 10).rounded() / 10 }
                segments.append(line)
            }
        }
    }

    /// One packet's whole journey, for animating it hop by hop.
    struct Flight: Equatable {
        let receivedAt: Date
        let replayStart: Date
        let points: [TraceRoute.Point]
        let kind: Kind
        var duration: TimeInterval { Double(points.count - 1) * hopDuration }
    }

    /// The packets received after `after` that crossed at least one located
    /// hop, oldest first.
    static func flights(
        packets: [Packet],
        after: Date,
        receiver: TraceRoute.Point?,
        locate: (Data) -> TraceRoute.Point?
    ) -> [Flight] {
        packets.compactMap { packet in
            guard packet.receivedAt > after,
                  let points = points(of: packet.data, receiver: receiver, locate: locate) else { return nil }
            // Drop repeats of the same spot (two hops at one contact).
            var distinct: [TraceRoute.Point] = []
            for point in points where point != distinct.last { distinct.append(point) }
            guard distinct.count >= 2 else { return nil }
            return Flight(receivedAt: packet.receivedAt, replayStart: packet.replayStart,
                          points: distinct, kind: Kind(packet.data.payloadType))
        }
    }

    /// The located points a flood packet passed through, from where it
    /// started to the connected node; nil for direct-routed packets.
    private static func points(
        of data: ParsedRxLogData,
        receiver: TraceRoute.Point?,
        locate: (Data) -> TraceRoute.Point?
    ) -> [TraceRoute.Point]? {
        guard data.routeType == .flood || data.routeType == .tcFlood else { return nil }
        var points: [TraceRoute.Point] = []
        if data.payloadType == .advert, data.packetPayload.count >= 32,
           let origin = locate(data.packetPayload.prefix(32)) {
            points.append(origin)
        }
        points += hops(of: data).compactMap(locate)
        if let receiver { points.append(receiver) }
        return points
    }
}
