import Foundation
import PocketAgentCore
import Testing
@testable import PocketAgent

/// ADR-066: the one-time removal of trial models. What stays, what goes, that it never runs twice,
/// and the trace it leaves.
@MainActor
struct ModelCleanupTests {
    /// Unique per test instance so parallel tests never share files or defaults.
    private let root: URL
    private let suite: String
    private let defaults: UserDefaults

    init() throws {
        let id = UUID().uuidString
        root = FileManager.default.temporaryDirectory
            .appending(path: "ModelCleanupTests-\(id)", directoryHint: .isDirectory)
        suite = "ModelCleanupTests-\(id)"
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    private var base: URL { root.appending(path: "Models", directoryHint: .isDirectory) }
    private var irodori: URL { root.appending(path: "IrodoriValidation", directoryHint: .isDirectory) }

    private func makeLog() -> MeasurementLog {
        MeasurementLog(fileURL: root.appending(path: "log.txt"))
    }

    @discardableResult
    private func write(_ path: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10_000).write(to: url)
        return url
    }

    @discardableResult
    private func model(_ id: String) throws -> URL {
        try write("models/\(id)/model.safetensors", in: base)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func run(log: MeasurementLog) -> ModelCleanup.Report? {
        ModelCleanup.runOnce(defaults: defaults, base: base, irodori: irodori, log: log)
    }

    // MARK: Keep or remove

    @Test func keepsWhatIsInUseAndRemovesTheRest() throws {
        defer { cleanUp() }
        let kept = [
            try model(MLXModelRegistry.default.id),
            try model(MLXModelRegistry.gemma4E2B.id),
            try write("\(ModelStorage.chibiPath)/chibi-tts-int4.gguf", in: base),
        ]
        let removed = [
            try model(MLXModelRegistry.qwen3_1_7B.id),
            try model(MLXModelRegistry.qwen3_4B.id),
            // Translation is on Apple by default.
            try model(PlamoModel.translate08B.repoID),
            // No verified marker: a partial download.
            try model(BigModel.phoneSmall.repoID),
            try model("someone/old-trial"),
            try write("stray/a.bin", in: base),
            try write("int8/model.bin", in: irodori),
        ]
        // User data sits beside the model directories.
        let userData = [try write("default.store", in: root), try write("Journal/entry.txt", in: root)]

        let report = try #require(run(log: makeLog()))

        for file in kept + userData { #expect(exists(file)) }
        for file in removed { #expect(!exists(file)) }
        #expect(!exists(irodori))
        #expect(Set(report.removed.map(\.id)) == [
            MLXModelRegistry.qwen3_1_7B.id, MLXModelRegistry.qwen3_4B.id, PlamoModel.translate08B.repoID,
            BigModel.phoneSmall.repoID, ModelCleanup.otherID, ModelCleanup.irodoriID,
        ])
        #expect(report.removed.count == removed.count)
        #expect(report.failed.isEmpty)
        #expect(Set(report.kept.map(\.id))
            == [MLXModelRegistry.default.id, MLXModelRegistry.gemma4E2B.id, ModelStorage.chibiPath])
    }

    @Test func keepsTheSelectedModelAndTheSelectedTranslationModel() throws {
        defer { cleanUp() }
        defaults.set(MLXModelRegistry.qwen3_4B.id, forKey: MLXModelStore.selectedModelKey)
        defaults.set(TranslationEngineChoice.plamo.rawValue, forKey: TranslationEngineChoice.storageKey)
        let kept = [
            try model(MLXModelRegistry.qwen3_4B.id),
            try model(MLXModelRegistry.default.id),
            try model(PlamoModel.translate08B.repoID),
        ]
        let other = try model(MLXModelRegistry.qwen3_1_7B.id)

        let report = try #require(run(log: makeLog()))

        for file in kept { #expect(exists(file)) }
        #expect(!exists(other))
        #expect(report.removed.map(\.id) == [MLXModelRegistry.qwen3_1_7B.id])
    }

    @Test func onlyACompleteBigModelIsKept() {
        let path = ModelStorage.path(ofRepo: BigModel.phoneSmall.repoID)
        #expect(ModelCleanup.keptPaths(selectedModelID: nil, translation: .apple, bigModelComplete: true)
            .contains(path))
        #expect(!ModelCleanup.keptPaths(selectedModelID: nil, translation: .apple, bigModelComplete: false)
            .contains(path))
    }

    /// A stored id that is no longer offered must not protect a leftover directory.
    @Test func anUnknownSelectionKeepsNothingExtra() {
        #expect(ModelCleanup.keptPaths(selectedModelID: "someone/old", translation: .apple, bigModelComplete: false)
            == ModelCleanup.keptPaths(selectedModelID: nil, translation: .apple, bigModelComplete: false))
    }

    @Test func linksAreNotFollowed() throws {
        defer { cleanUp() }
        let outside = try write("outside/a.bin", in: root)
        try FileManager.default.createDirectory(
            at: base.appending(path: "models"), withIntermediateDirectories: true)
        for link in [base.appending(path: "models/linked"), root.appending(path: "IrodoriValidation")] {
            try FileManager.default.createSymbolicLink(
                at: link, withDestinationURL: root.appending(path: "outside"))
        }

        let report = try #require(run(log: makeLog()))

        #expect(exists(outside))
        #expect(report.removed.isEmpty)
    }

    // MARK: Only once

    @Test func neverRunsASecondTime() throws {
        defer { cleanUp() }
        let log = makeLog()
        try write("int8/model.bin", in: irodori)
        #expect(run(log: log) != nil)

        // Downloaded again on purpose after the cleanup.
        let voice = try write("int8/model.bin", in: irodori)
        let candidate = try model(MLXModelRegistry.qwen3_4B.id)

        #expect(run(log: log) == nil)
        #expect(exists(voice))
        #expect(exists(candidate))
        #expect(log.entries.count == 1)
    }

    /// Nothing to remove on a new install, and later downloads are safe there too.
    @Test func aNewInstallUsesUpTheOneRun() throws {
        defer { cleanUp() }
        let log = makeLog()
        let report = try #require(run(log: log))
        #expect(report.removed.isEmpty)
        #expect(report.freedBytes == 0)

        let voice = try write("int8/model.bin", in: irodori)
        #expect(run(log: log) == nil)
        #expect(exists(voice))
    }

    // MARK: Trace

    @Test func leavesTheReportForTheStorageScreenAndTheLog() throws {
        defer { cleanUp() }
        #expect(ModelCleanup.lastReport(defaults: defaults) == nil)
        try model(MLXModelRegistry.default.id)
        let candidate = try model(MLXModelRegistry.qwen3_4B.id)
        let voice = try write("int8/model.bin", in: irodori)
        let expected = ModelStorage.allocatedBytes(at: candidate.deletingLastPathComponent())
            + ModelStorage.allocatedBytes(at: voice.deletingLastPathComponent())
        let log = makeLog()

        let report = try #require(run(log: log))

        #expect(report.freedBytes == expected)
        #expect(ModelCleanup.lastReport(defaults: defaults) == report)
        #expect(log.entries.map(\.line) == [report.logLine])
        // The screen's copy outlives the log.
        try log.clear()
        #expect(ModelCleanup.lastReport(defaults: defaults) == report)
    }

    @Test func logLineHasIdsAndNumbersButNoUnknownNames() throws {
        defer { cleanUp() }
        try model("someone/secret-name")
        let line = try #require(run(log: makeLog())).logLine
        #expect(line.contains("removed[other]="))
        #expect(!line.contains("secret"))

        let report = ModelCleanup.Report(
            at: Date(timeIntervalSince1970: 0),
            removed: [.init(id: "irodori", bytes: 30), .init(id: "other", bytes: 12)],
            failed: [.init(id: "other", bytes: 5)],
            kept: [.init(id: "chibi", bytes: 10)])
        #expect(report.logLine == "model.cleanup freed_bytes=42 removed=2 failed=1 kept=1 "
            + "removed[irodori]=30 removed[other]=12 failed[other]=5 kept[chibi]=10")
    }

    @Test func namesAreReadableOnTheScreen() {
        #expect(ModelCleanup.displayName(ofID: MLXModelRegistry.qwen3_4B.id) == MLXModelRegistry.qwen3_4B.displayName)
        #expect(ModelCleanup.displayName(ofID: ModelCleanup.irodoriID) == "Irodori TTS v5 INT8")
        #expect(ModelCleanup.displayName(ofID: ModelCleanup.otherID) == "その他")
    }
}
