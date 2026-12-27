import Foundation
import PocketAgentCore

/// The measurement-log lines that are built from spoken or generated text.
/// They carry counts and timings only, never the text itself (ADR-026, ADR-053):
/// the log can leave the device (copy, share sheet, GitHub Issue).
enum MeasurementLogLines {
    /// One language decision of the bilingual gate: language, reason, score and lengths.
    static func bilingualDecision(
        language: String?, reasonLabel: String, score: String,
        accepted: [LaneCandidate], rejected: [LaneCandidate]
    ) -> String {
        let shown = accepted.reduce(0) { $0 + $1.text.count }
        let dropped = rejected.map { "\($0.language):\($0.text.count) 字" }.joined(separator: " / ")
        return "  判定[\(language ?? "-") \(reasonLabel)] \(shown) 字 \(score)"
            + (dropped.isEmpty ? "" : " ✕ \(dropped)")
    }

    /// Lines written by builds before ADR-053, which carried recognized text or summary bodies.
    /// They are dropped when the log is loaded, so an old log never leaves the device with them.
    static func isLegacyContentLine(_ line: String) -> Bool {
        line.hasPrefix("  > ") || line.hasPrefix("  [") || line.contains(" / 本文先頭: ")
    }
}
