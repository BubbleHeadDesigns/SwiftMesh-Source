//
//  WeatherPostDetector.swift
//  SwiftMesh
//
//  Heuristic content classifier for the "Weather Posts Only" channel
//  filter (ChatDetailView) — matches bot-style forecast/reading posts
//  (temperature, humidity, pressure, wind) by pattern, since there's no
//  structured weather payload type on the wire to key off of instead.
//

import Foundation

enum WeatherPostDetector {
    /// Degree-with-unit readings ("72°F", "22.5 C", "-4°") and named
    /// weather measurements together cover both a bare sensor reading
    /// ("68F 45% RH") and a prose forecast ("Partly cloudy, high near 70,
    /// winds 5-10 mph") without requiring every post to carry all of them.
    private static let patterns: [NSRegularExpression] = [
        #"[-+]?\d{1,3}(\.\d+)?\s*°?\s*[FC]\b"#,
        #"\bhumidity\b"#,
        #"\bforecast\b"#,
        #"\bbarometric\b"#,
        #"\bprecipitation\b"#,
        #"\bwind[s]?\b.{0,15}\bmph\b"#,
        #"\bwind[s]?\b.{0,15}\bkph\b"#,
        #"\b\d{1,4}\s*(hPa|inHg|mb)\b"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func isWeatherPost(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}
