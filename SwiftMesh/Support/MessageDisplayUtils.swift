import Foundation

/// Utilities for parsing and grouping chat messages for display.
public enum MessageDisplayUtils {
    /// Best-effort read of the "Callsign: message" convention used in
    /// channel traffic. Returns the leading label if it looks plausible.
    public static func leadingCallsign(in text: String) -> String? {
        guard let colonIndex = text.firstIndex(of: ":") else { return nil }
        let label = text[text.startIndex..<colonIndex].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, label.count <= 30, label.contains(where: { $0.isLetter }) else { return nil }
        return label
    }

    /// Returns a lightweight grouping key used to group messages in a
    /// transcript. The caller can provide closures to compute the values
    /// relevant to their model types.
    public static func isSameRun(
        earlierSenderKey: String,
        laterSenderKey: String,
        earlierReceivedAt: Date,
        laterReceivedAt: Date,
        maxGapSeconds: TimeInterval = 300
    ) -> Bool {
        earlierSenderKey == laterSenderKey && laterReceivedAt.timeIntervalSince(earlierReceivedAt) <= maxGapSeconds
    }
}
