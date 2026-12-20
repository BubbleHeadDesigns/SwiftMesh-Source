//
//  NodeCLIReply.swift
//  SwiftMesh
//
//  Reading the text replies of the MeshCore CLI, shared by the companion
//  (CMD_RUN_CLI_COMMAND) and repeater/room/sensor (remote CLI) settings.
//  Formats checked against the v1.19.0 firmware source (CommonCLI.cpp,
//  CommonGpsPrefs.cpp, companion_radio/MyMesh.cpp):
//  - a `get` replies "> value";
//  - a successful `set` replies "OK" (sometimes "OK - detail") or, for a
//    few companion settings, "> detail";
//  - failures start "Error" or "Err"; a command the build doesn't have
//    replies "Unknown command" (companion) or "unknown config: …" (a `set`
//    on CommonCLI nodes).
//

import Foundation

enum NodeCLIReply {
    /// The value of a "> value" reply, trimmed; nil for anything else.
    static func value(_ reply: String) -> String? {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(">") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    static func isError(_ reply: String) -> Bool {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "("))
            .lowercased()
        return trimmed.hasPrefix("err") || trimmed.hasPrefix("unknown command")
            || trimmed.hasPrefix("unknown config") || trimmed == "> unsupported"
    }

    /// A reply that means this firmware or board doesn't have the setting,
    /// as opposed to a rejected value.
    static func isUnsupported(_ reply: String) -> Bool {
        let lower = reply.lowercased()
        return lower.contains("unknown command") || lower.contains("unknown config")
            || lower.contains("unsupported") || lower.contains("not supported")
            || lower.contains("not found")
    }

    /// "> 0 (continuous)" → 0, "> 600" → 600. Seconds.
    static func gpsPeriodSeconds(_ reply: String) -> Int? {
        guard let value = value(reply) else { return nil }
        return Int(value.split(separator: " ").first ?? "")
    }

    /// A timezone offset in hours, e.g. "> 5.5" or "> -3.75".
    static func hours(_ reply: String) -> Double? {
        value(reply).flatMap(Double.init)
    }

    /// "1h", "30m", "45s", "2d": the `gps period` argument for `seconds`,
    /// using the largest whole unit.
    static func durationArgument(seconds: Int) -> String {
        guard seconds > 0 else { return "0" }
        for (unit, size) in [("d", 86_400), ("h", 3_600), ("m", 60)] where seconds % size == 0 {
            return "\(seconds / size)\(unit)"
        }
        return "\(seconds)"
    }
}

/// `advert.loc` on repeaters, rooms and sensors (v1.19; `gps advert` before).
enum AdvertLocationPolicy: String, CaseIterable, Identifiable {
    case none, share, prefs

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        // CommonCLI::buildAdvertData: none = no position; share = the GPS
        // receiver's live position; prefs = the saved lat/lon.
        case .none: "Don't Share Location"
        case .share: "Share Live GPS Position"
        case .prefs: "Share Saved Position"
        }
    }
}
