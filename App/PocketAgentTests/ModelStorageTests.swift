import Foundation
import Testing
@testable import PocketAgent

/// ADR-065: disk usage of the downloaded models, and which leftover directories may be deleted.
struct ModelStorageTests {
    /// Unique per test instance so parallel tests never share files.
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "ModelStorageTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var base: URL { root.appending(path: "Models", directoryHint: .isDirectory) }
    private var irodori: URL { root.appending(path: "Irodori", directoryHint: .isDirectory) }

    private let known: Set<String> = ["models/owner/known"]

    @discardableResult
    private func write(_ bytes: Int, to path: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    private func allocated(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
        return Int64(try #require(values.totalFileAllocatedSize))
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Size

    @Test func directorySizeAddsNestedAndHiddenFiles() throws {
        defer { cleanUp() }
        let files = [
            try write(10_000, to: "a.bin", in: base),
            try write(50_000, to: "nested/deep/b.bin", in: base),
            try write(5_000, to: ".cache/c.bin", in: base),
        ]
        let expected = try files.map { try allocated($0) }.reduce(0, +)

        #expect(expected >= 65_000)
        #expect(ModelStorage.allocatedBytes(at: base) == expected)
    }

    @Test func missingDirectoryIsZero() {
        #expect(ModelStorage.allocatedBytes(at: base) == 0)
    }

    @Test func linkedFilesOutsideTheDirectoryAreNotCounted() throws {
        defer { cleanUp() }
        let expected = try allocated(write(10_000, to: "a.bin", in: base))
        try write(200_000, to: "big.bin", in: root.appending(path: "outside"))
        try FileManager.default.createSymbolicLink(
            at: base.appending(path: "link"), withDestinationURL: root.appending(path: "outside"))

        #expect(ModelStorage.allocatedBytes(at: base) == expected)
    }

    // MARK: Unknown directories

    @Test func unknownDirectoriesAreListedWithoutTheKnownOnes() throws {
        defer { cleanUp() }
        try write(10_000, to: "models/owner/known/a.bin", in: base)
        let old = try write(20_000, to: "models/owner/old/a.bin", in: base)
        let other = try write(30_000, to: "models/another/model/a.bin", in: base)
        let stray = try write(40_000, to: "stray/a.bin", in: base)
        // Left behind after a model is deleted: nothing to free, so not listed.
        try FileManager.default.createDirectory(
            at: base.appending(path: "models/empty"), withIntermediateDirectories: true)

        let expected: [ModelStorage.Unknown] = [
            .init(path: "models/another/model", bytes: try allocated(other)),
            .init(path: "models/owner/old", bytes: try allocated(old)),
            .init(path: "stray", bytes: try allocated(stray)),
        ]
        #expect(ModelStorage.unknownDirectories(in: base, known: known) == expected)
    }

    @Test func ownerDirectoryHoldingOnlyFilesIsListedItself() throws {
        defer { cleanUp() }
        let file = try write(10_000, to: "models/loose/a.bin", in: base)

        let expected = [ModelStorage.Unknown(path: "models/loose", bytes: try allocated(file))]
        #expect(ModelStorage.unknownDirectories(in: base, known: known) == expected)
    }

    @Test func missingBaseHasNoUnknownDirectories() {
        #expect(ModelStorage.unknownDirectories(in: base, known: known).isEmpty)
    }

    @Test func unknownNameDropsTheCommonPrefix() {
        #expect(ModelStorage.Unknown(path: "models/owner/old", bytes: 1).name == "owner/old")
        #expect(ModelStorage.Unknown(path: "stray", bytes: 1).name == "stray")
    }

    /// Every model the app can download is a known one, so it never shows up under その他.
    @Test func everyDownloadSourceIsKnown() {
        let paths = ModelStorage.knownPaths
        for model in MLXModelRegistry.all { #expect(paths.contains("models/\(model.id)")) }
        #expect(paths.contains("models/\(PlamoModel.translate08B.repoID)"))
        #expect(paths.contains("models/\(BigModel.phoneSmall.repoID)"))
        #expect(!paths.contains("models/\(MLXModelRegistry.supersededGemmaID)"))
    }

    /// The default voice lives beside `models`: it must count as a model, not as a leftover (ADR-066).
    @Test func chibiIsAKnownModelAndNotALeftover() async throws {
        defer { cleanUp() }
        let voice = try allocated(write(10_000, to: "\(ModelStorage.chibiPath)/a.gguf", in: base))
        #expect(ChibiModelStore.defaultDirectory.path
            == MLXModelStore.baseDirectory.appending(path: ModelStorage.chibiPath).path)

        let usage = await ModelStorage.scan(base: base, irodori: irodori)

        #expect(usage.chibiBytes == voice)
        #expect(usage.unknown.isEmpty)
        #expect(usage.totalBytes == voice)
        #expect(throws: ModelStorage.DeletionRefused.self) {
            try ModelStorage.deleteUnknown(path: ModelStorage.chibiPath, in: base, known: ModelStorage.knownPaths)
        }
    }

    // MARK: Deletion

    @Test func deletingAnUnknownDirectoryKeepsItsNeighbours() throws {
        defer { cleanUp() }
        let kept = try write(100, to: "models/owner/known/a.bin", in: base)
        let old = try write(100, to: "models/owner/old/a.bin", in: base)

        try ModelStorage.deleteUnknown(path: "models/owner/old", in: base, known: known)

        #expect(!exists(old))
        #expect(!exists(base.appending(path: "models/owner/old")))
        #expect(exists(kept))
    }

    @Test(arguments: [
        "", ".", "..", "/", "/etc", "../outside", "models/../../outside", "models/./owner/old",
        "models//owner/old", "models/owner/old/", "models", "models/owner", "models/owner/known",
        "models/owner/known/sub", "models/owner/missing",
    ])
    func unsafePathsAreRefused(path: String) throws {
        defer { cleanUp() }
        let files = [
            try write(100, to: "a.bin", in: root.appending(path: "outside")),
            try write(100, to: "models/owner/known/sub/a.bin", in: base),
            try write(100, to: "models/owner/old/a.bin", in: base),
        ]

        #expect(throws: ModelStorage.DeletionRefused.self) {
            try ModelStorage.deleteUnknown(path: path, in: base, known: known)
        }
        for file in files { #expect(exists(file)) }
    }

    @Test func linksLeadingOutsideAreRefused() throws {
        defer { cleanUp() }
        let outside = root.appending(path: "outside")
        let file = try write(100, to: "model/a.bin", in: outside)
        try write(100, to: "models/owner/known/a.bin", in: base)
        try FileManager.default.createSymbolicLink(
            at: base.appending(path: "models/linked"), withDestinationURL: outside)

        for path in ["models/linked", "models/linked/model"] {
            #expect(throws: ModelStorage.DeletionRefused.self) {
                try ModelStorage.deleteUnknown(path: path, in: base, known: known)
            }
        }
        #expect(exists(file))
        #expect(ModelStorage.unknownDirectories(in: base, known: known).isEmpty)
    }

    // MARK: Total

    @Test func scanAddsUpModelsIrodoriAndUnknown() async throws {
        defer { cleanUp() }
        let modelPath = "models/\(MLXModelRegistry.default.id)"
        let model = try allocated(write(10_000, to: "\(modelPath)/a.bin", in: base))
        let old = try allocated(write(20_000, to: "models/owner/old/a.bin", in: base))
        let voice = try allocated(write(30_000, to: "voice.bin", in: irodori))

        let usage = await ModelStorage.scan(base: base, irodori: irodori)

        #expect(usage.bytes(ofRepo: MLXModelRegistry.default.id) == model)
        #expect(usage.bytes(ofRepo: PlamoModel.translate08B.repoID) == 0)
        #expect(usage.irodoriBytes == voice)
        #expect(usage.unknown.map(\.path) == ["models/owner/old"])
        #expect(usage.totalBytes == model + old + voice)
    }

    @Test func sizesAreShownInDecimalUnits() {
        #expect(ModelStorage.sizeText(0) == "0 MB")
        #expect(ModelStorage.sizeText(4_096) == "1 MB 未満")
        #expect(ModelStorage.sizeText(573_126_848) == "573 MB")
        #expect(ModelStorage.sizeText(2_636_412_921) == "2.6 GB")
        #expect(ModelStorage.sizeText(20_352_447_020) == "20.4 GB")
    }

    // MARK: Monitor

    @Test @MainActor func monitorDropsADeletedDirectoryFromTheList() async throws {
        defer { cleanUp() }
        try write(10_000, to: "models/owner/old/a.bin", in: base)
        let monitor = ModelStorageMonitor(base: base, irodori: irodori)
        #expect(monitor.usage == nil)
        await monitor.refresh()
        let item = try #require(monitor.usage?.unknown.first)

        #expect(await monitor.delete(item))

        #expect(monitor.usage?.unknown.isEmpty == true)
        #expect(monitor.usage?.totalBytes == 0)
    }
}
