import Foundation
import Testing
@testable import PocketAgent

/// The Swift wrapper and the model store of chibi-tts (ADR-058), without the model files:
/// they are downloaded on the device and never bundled, so synthesis itself is a device check
/// (docs/verification/2026-12-27-chibi-tts-check.md).
struct ChibiEngineTests {
    @Test func mapsEveryStatusOfTheCABI() {
        #expect(ChibiError(status: 1) == .invalidInput)
        #expect(ChibiError(status: 2) == .modelError)
        #expect(ChibiError(status: 3) == .unreadable)
        #expect(ChibiError(status: 4) == .inferenceError)
        #expect(ChibiError(status: 5) == .internalError)
        #expect(ChibiError(status: 99) == .unknownStatus(99))
    }

    @Test func notAModelThrowsModelError() {
        #expect(throws: ChibiError.modelError) { try ChibiSynthesizer(model: Data([0, 0, 0, 0])) }
        #expect(throws: ChibiError.invalidInput) { try ChibiSynthesizer(model: Data()) }
        #expect(throws: ChibiError.modelError) {
            try ChibiReader(model: Data([0]), words: Data("bad header".utf8))
        }
        #expect(throws: ChibiError.modelError) {
            try ChibiSpeaker(tts: Data([0, 0, 0, 0]), yomi: Data([0]), words: Data("bad header".utf8))
        }
    }

    @Test func loadRefusesFilesThatDoNotMatchThePins() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: ChibiError.modelFilesInvalid) {
            try await ChibiSpeaker.load(directory: directory)
        }
    }

    @Test func decodesTheMetadataOfTheCABI() throws {
        let json = #"{"symbols":["<pad>","a"],"voices":["yamato","mio"],"pitch_values":4,"max_tokens":256,"sample_rate":24000}"#
        let metadata = try JSONDecoder().decode(ChibiMetadata.self, from: Data(json.utf8))
        #expect(metadata == ChibiMetadata(
            symbols: ["<pad>", "a"], voices: ["yamato", "mio"], pitchValues: 4, maxTokens: 256, sampleRate: 24_000))
    }

    @Test func pinsMatchUpstreamCatalog() {
        // chibi-runtime js/catalog.mjs at 2f92f5b (ADR-058).
        #expect(ChibiModelPins.tts.revision == "f1d97065f3bd87586e2af41aef24e9acc8569c95")
        #expect(ChibiModelPins.tts.size == 3_100_096)
        #expect(ChibiModelPins.yomi.revision == "d76d99c3c193db5bdd3086cb1723e80fb70749fd")
        #expect(ChibiModelPins.yomi.size == 6_764_960)
        #expect(ChibiModelPins.words.size == 193_974)
        #expect(ChibiModelPins.totalBytes == 10_059_030)
        let manifest = #"{"files":["#
            + ChibiModelPins.files.map { #"{"path":"\#($0.localName)","size":\#($0.size),"sha256":"\#($0.sha256)"}"# }
                .joined(separator: ",")
            + "]}"
        #expect((try? ManifestModelVerifier.parseManifest(Data(manifest.utf8))) == ChibiModelPins.manifest)
    }

    // MARK: Store

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "chibi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes files of the pinned sizes but the wrong content, as a corrupted download would.
    private struct WrongContentFetcher: ChibiFileFetching {
        func fetch(_ file: ChibiModelFile, to destination: URL) async throws {
            try Data(count: Int(file.size)).write(to: destination)
        }
    }

    private struct FailingFetcher: ChibiFileFetching {
        struct Offline: Error {}
        func fetch(_ file: ChibiModelFile, to destination: URL) async throws { throw Offline() }
    }

    @MainActor
    @Test func removesFilesThatFailVerification() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChibiModelStore(directory: directory, fetcher: WrongContentFetcher())
        #expect(store.installedDirectory == nil)

        store.startDownload()
        await store.waitForDownload()

        #expect(store.installedDirectory == nil)
        #expect(store.message == ChibiModelStore.downloadFailedText)
        #expect(!store.busy)
        for file in ChibiModelPins.files {
            #expect(!FileManager.default.fileExists(atPath: directory.appending(path: file.localName).path))
        }
    }

    @MainActor
    @Test func aFailedFetchLeavesNothingInstalled() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChibiModelStore(directory: directory, fetcher: FailingFetcher())

        store.startDownload()
        await store.waitForDownload()

        #expect(store.installedDirectory == nil)
        #expect(store.message == ChibiModelStore.downloadFailedText)
    }

    @MainActor
    @Test func filesOfThePinnedSizesCountAsInstalledAndDeleteRemovesThem() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for file in ChibiModelPins.files {
            try Data(count: Int(file.size)).write(to: directory.appending(path: file.localName))
        }
        let store = ChibiModelStore(directory: directory, fetcher: FailingFetcher())
        #expect(store.installedDirectory == directory)

        var released = false
        await store.delete { released = true }

        #expect(released)
        #expect(store.installedDirectory == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
