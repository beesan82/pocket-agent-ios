import Foundation
import PocketAgentCore
import Testing
@testable import PocketAgent

/// ADR-026 / ADR-053: the measurement log carries counts and timings, never spoken or generated text.
@MainActor
struct MeasurementLogLinesTests {
    private static let spoken = "来週の役員会で人事異動を発表する予定です"

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "measurement-log-lines-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "measurement-log.txt")
    }

    @Test func bilingualDecisionLineHasLengthsButNotTheUtterances() {
        func candidate(_ language: String, _ text: String) -> LaneCandidate {
            LaneCandidate(language: language, text: text, confidence: 0.8, start: 0, end: 1, arrivedAt: 1)
        }
        let line = MeasurementLogLines.bilingualDecision(
            language: "ja", reasonLabel: "比較負け", score: "0.80",
            accepted: [candidate("ja", Self.spoken)], rejected: [candidate("en", "confidential plan")])

        #expect(line == "  判定[ja 比較負け] \(Self.spoken.count) 字 0.80 ✕ en:17 字")
        #expect(!line.contains(Self.spoken))
        #expect(!line.contains("confidential"))
        #expect(!MeasurementLogLines.isLegacyContentLine(line))
    }

    @Test func legacyContentLinesAreRecognized() {
        #expect(MeasurementLogLines.isLegacyContentLine("  > \(Self.spoken)"))
        #expect(MeasurementLogLines.isLegacyContentLine("  [ja 単独] \(Self.spoken) 0.80"))
        #expect(MeasurementLogLines.isLegacyContentLine(
            "要約（短文・入力66字）: 所要 3.0 秒 / 出力 54 tokens / 17.9 tokens/s / 見出し: 予定 / 本文先頭: 来週の"))
        #expect(!MeasurementLogLines.isLegacyContentLine(
            "音声30秒テスト結果: 確定テキスト 20 字 / 用語補正 0 件"))
        #expect(!MeasurementLogLines.isLegacyContentLine(
            "要約（短文・入力66字）: 所要 3.0 秒 / 出力 54 tokens / 18.0 tokens/s / 見出し 6 字 / 本文 30 字"))
        #expect(!MeasurementLogLines.isLegacyContentLine("モデル読み込み完了: Qwen2.5 1.5B 0.6 秒"))
    }

    /// A log written by an earlier build still holds what was said: loading drops those lines,
    /// in memory and on disk, and keeps the measurements.
    @Test func loadingDropsLegacyContentLinesFromMemoryAndDisk() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let old = MeasurementLog(fileURL: url)
        old.append("音声30秒テスト結果: 確定テキスト 20 字 / 用語補正 0 件")
        old.append("  > \(Self.spoken)")
        old.append("  [ja 単独] \(Self.spoken) 0.80")
        old.append("メモリ（読み込み後）: MLX active 831 MB / 利用可能 2066 MB")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("役員会"))

        let reloaded = MeasurementLog(fileURL: url)

        #expect(reloaded.entries.map(\.line) == [
            "音声30秒テスト結果: 確定テキスト 20 字 / 用語補正 0 件",
            "メモリ（読み込み後）: MLX active 831 MB / 利用可能 2066 MB",
        ])
        #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("役員会"))
        let rendered = reloaded.render(deviceInfo: "iPhone15,4 / iOS 27.0", appVersion: "0.0.1 (32)")
        #expect(!rendered.contains("役員会"))
    }
}
