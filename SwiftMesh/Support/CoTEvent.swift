//
//  CoTEvent.swift
//  SwiftMesh
//
//  Cursor-on-Target (CoT) XML event generation against the public TAK/CoT
//  schema (the open, DoD-originated event format ATAK/WinTAK/TAK Server all
//  speak, not anything mesh-client-specific, so the clean-room constraint
//  this project otherwise works under doesn't apply here).
//
//  Two event shapes are produced: a position report (PLI, Position
//  Location Information) for self/contacts, and an emergency/911 alert for
//  a MECP incident, plus the matching cancel. The emergency <detail>
//  shape (`<emergency alert="true" type="911 Alert">`) follows the
//  convention used across the broader TAK ecosystem (ATAK's own 911
//  button, FreeTAKServer, PyTAK). This project has no physical TAK/ATAK
//  install to confirm rendering against, so treat it the same as any other
//  best-effort, unverified-against-real-software piece called out elsewhere
//  in SwiftMesh.
//

import Foundation

enum CoTEvent {
    /// CoT's own timestamp format: ISO 8601 with milliseconds, UTC.
    /// A Sendable format style rather than ISO8601DateFormatter, which a
    /// shared static can't hold under strict concurrency. Same output:
    /// UTC with milliseconds, e.g. 2026-11-04T17:00:00.123Z.
    private static let timeFormatter = TimeFormatter()

    private struct TimeFormatter: Sendable {
        private let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        func string(from date: Date) -> String { style.format(date) }
    }

    /// Fixed precision (7 places, about 1 cm) rather than Double's default
    /// description, which switches to scientific notation (`1e-05`) for
    /// coordinates within ~11 m of the equator or prime meridian.
    /// `String(format:)` without a locale always uses `.` as the separator.
    static func formatCoordinate(_ value: Double) -> String {
        String(format: "%.7f", value)
    }

    /// Escapes the handful of characters CoT's XML can't carry literally.
    /// Every string interpolated into the XML below goes through this:
    /// callsigns and freetext are user-controlled (a radio operator's own
    /// name, or MECP freetext relayed from the mesh), so this isn't just
    /// well-formedness, it's the only thing standing between a hostile
    /// callsign/freetext and injecting extra XML into the event sent to a
    /// TAK Server or ATAK/WinTAK on the network.
    private static func xmlEscape(_ string: String) -> String {
        // XML 1.0 forbids most C0 control characters and U+FFFE/U+FFFF even
        // when escaped. Names and MECP freetext arrive over the air, so one
        // stray control byte would make the whole event ill-formed, which on
        // a TAK Server stream can drop the connection for what follows.
        let scalars = string.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: return true
            case 0x00...0x1F, 0xFFFE, 0xFFFF: return false
            default: return true
            }
        }
        return String(String.UnicodeScalarView(scalars))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func point(latitude: Double?, longitude: Double?) -> String {
        #"<point lat="\#(formatCoordinate(latitude ?? 0))" lon="\#(formatCoordinate(longitude ?? 0))" hae="9999999.0" ce="9999999.0" le="9999999.0"/>"#
    }

    /// A position report for this device or a mesh contact. `type` defaults
    /// to ATAK's own self-reporting type ("a-f-G-U-C", friendly ground
    /// unit) since every mesh participant SwiftMesh knows about is someone
    /// on the same mesh.
    ///
    /// `lastHeard` is when the position was actually observed. It becomes
    /// the event's `start`, so a TAK client sees the real age of the fix
    /// rather than the time SwiftMesh happened to re-send it; `staleAt`
    /// should likewise be anchored to the observation, not to now.
    static func positionReport(
        uid: String,
        callsign: String,
        latitude: Double,
        longitude: Double,
        type: String = "a-f-G-U-C",
        lastHeard: Date? = nil,
        staleAt: Date? = nil,
        now: Date = .now
    ) -> String {
        let time = timeFormatter.string(from: now)
        let start = timeFormatter.string(from: min(lastHeard ?? now, now))
        let stale = timeFormatter.string(from: staleAt ?? now.addingTimeInterval(600))
        let remarks = lastHeard.map { "<remarks>Last heard on mesh \(timeFormatter.string(from: $0))</remarks>\n" } ?? ""
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <event version="2.0" uid="\(xmlEscape(uid))" type="\(xmlEscape(type))" time="\(time)" start="\(start)" stale="\(stale)" how="m-g">
        \(point(latitude: latitude, longitude: longitude))
        <detail>
        <contact callsign="\(xmlEscape(callsign))"/>
        \(remarks)</detail>
        </event>

        """
    }

    /// A MECP MAYDAY/URGENT report as a CoT 911 alert. `latitude`/
    /// `longitude` are `nil` when the sender's position isn't known from
    /// anything SwiftMesh has heard. The point element is still required
    /// by the schema, so an unknown position is encoded as 0/0 with
    /// `ce`/`le` left at the "no accuracy data" sentinel, rather than
    /// omitted (which real TAK clients don't reliably handle).
    static func emergencyAlert(
        uid: String,
        callsign: String,
        severityLabel: String,
        codesText: String,
        freetext: String,
        latitude: Double?,
        longitude: Double?,
        firstHeard: Date? = nil,
        staleAfter: TimeInterval = 600,
        now: Date = .now
    ) -> String {
        let time = timeFormatter.string(from: now)
        // `start` is when the emergency was first heard, so a periodic
        // re-send of a still-open alert reads as the same, older emergency
        // rather than a brand-new 911 every 30 seconds.
        let start = timeFormatter.string(from: min(firstHeard ?? now, now))
        let stale = timeFormatter.string(from: now.addingTimeInterval(staleAfter))
        var remarks = "MECP \(severityLabel): \(codesText)"
        if !freetext.isEmpty { remarks += " (\(freetext))" }
        if latitude == nil || longitude == nil { remarks += " [position unknown]" }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <event version="2.0" uid="\(xmlEscape(uid))" type="a-f-G-U-C" time="\(time)" start="\(start)" stale="\(stale)" how="h-e">
        \(point(latitude: latitude, longitude: longitude))
        <detail>
        <contact callsign="\(xmlEscape(callsign))"/>
        <emergency alert="true" type="911 Alert">\(xmlEscape(remarks))</emergency>
        <remarks>\(xmlEscape(remarks))</remarks>
        </detail>
        </event>

        """
    }

    /// Clears a previously sent emergency alert. Same `uid`, callsign, and
    /// (when known) position as the alert, so a TAK client tracking the
    /// earlier marker clears it in place instead of renaming or moving it
    /// first. Matches the cancel convention used across the open TAK
    /// ecosystem (FreeTAKServer, PyTAK); not independently confirmed
    /// against ATAK/WinTAK themselves (see this file's header).
    static func emergencyCancel(
        uid: String,
        callsign: String,
        latitude: Double?,
        longitude: Double?,
        now: Date = .now
    ) -> String {
        let time = timeFormatter.string(from: now)
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <event version="2.0" uid="\(xmlEscape(uid))" type="a-f-G-U-C" time="\(time)" start="\(time)" stale="\(time)" how="h-e">
        \(point(latitude: latitude, longitude: longitude))
        <detail>
        <contact callsign="\(xmlEscape(callsign))"/>
        <emergency alert="false" type="Cancel"/>
        </detail>
        </event>

        """
    }
}
