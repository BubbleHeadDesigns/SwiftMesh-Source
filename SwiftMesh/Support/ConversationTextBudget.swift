import Foundation

/// Builds a " | "-joined string from parts in priority order, adding each
/// only while the running total still fits `maxBytes`. Lower-priority parts
/// are dropped entirely rather than truncating mid-string.
public enum ConversationTextBudget {
    public static func assembleWithinBudget(_ parts: [String], maxBytes: Int) -> String {
        var result = ""
        for part in parts {
            let candidate = result.isEmpty ? part : "\(result) | \(part)"
            if candidate.lengthOfBytes(using: .utf8) <= maxBytes {
                result = candidate
            } else {
                break
            }
        }
        return result
    }
}
