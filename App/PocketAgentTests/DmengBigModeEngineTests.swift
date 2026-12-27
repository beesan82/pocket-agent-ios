import AgentRunKit
import Foundation
import PocketAgentCore
import PocketAgentRuntime
import Testing
@testable import PocketAgent

/// The dmeng-backed big-mode engine (ADR-055, plan stage 3b). The 20 GB model set is never
/// present in CI: these tests cover the error surface (missing / corrupt directory), the default
/// location, and the simulator answer. The real-model smoke test runs only where the set has
/// been downloaded and verified (same pattern as `LlamaCppPlamoEngineTests`).
struct DmengBigModeEngineTests {
    private func temporaryDirectory(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "bigmode-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func missingModelDirectoryThrowsModelNotDownloaded() async {
        let directory = temporaryDirectory("missing")

        await #expect(throws: DmengBigModeEngine.OpenError.modelNotDownloaded) {
            _ = try await DmengBigModeEngine.open(directory: directory)
        }
        // The engine writes `.dmeng/` inside the model directory; it must not create a missing one.
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func emptyModelFilesThrowLoadFailed() async throws {
        let directory = temporaryDirectory("corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }
        // The directory is there, but the manifest and parts it names are empty files.
        for path in [BigModelStore.manifestFileName, "config.json", "embeddings.safetensors", "store/layer_00.bin"] {
            let url = directory.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }

        await #expect(throws: DmengBigModeEngine.OpenError.loadFailed) {
            _ = try await DmengBigModeEngine.open(directory: directory)
        }
    }

    @MainActor
    @Test func defaultDirectoryMatchesTheStoreLayout() {
        let store = BigModelStore()

        #expect(DmengBigModeEngine.defaultDirectory() == HubBigModelDownloader.directory(of: store.model, at: store.baseDirectory))
        #expect(DmengBigModeEngine.defaultDirectory() == store.directory)
    }

    @Test func simulatorIsUnsupported() {
        #if targetEnvironment(simulator)
        #expect(DmengBigModeEngine.unavailableReason == .simulatorUnsupported)
        #else
        #expect(DmengBigModeEngine.unavailableReason == nil)
        #endif
    }

    /// Real-model smoke test: runs only on a device where the set is downloaded and verified
    /// (BIGMODE_MODEL_DIR, or the store's location). Skipped in CI and on the simulator.
    @Test func realModelSummarizesWhenTheSetIsPresent() async throws {
        guard DmengBigModeEngine.unavailableReason == nil else { return }
        let directory = ProcessInfo.processInfo.environment["BIGMODE_MODEL_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DmengBigModeEngine.defaultDirectory()
        let marker = directory.appending(path: BigModelStore.verifiedMarkerFileName)
        guard FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return }

        let engine = try await DmengBigModeEngine.open(directory: directory)
        defer { engine.release() }
        let prompt = try await TokenizerBigModePrompt.load(directory: directory)
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        var summary = ""
        for try await piece in JournalAssistant(client: client).summarize("今日は午前に会議があり、午後は資料を直した。夕方に散歩をした。") {
            summary += piece
        }

        #expect(!summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
