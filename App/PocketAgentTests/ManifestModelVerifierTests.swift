import CryptoKit
import Foundation
import Testing
@testable import PocketAgent

/// Spike S2 (ADR-054): manifest verification and glob selection for streaming-MoE model sets.
/// Fixtures are real files in a temporary directory; nothing touches the network.
struct ManifestModelVerifierTests {
    /// SHA-256 of the empty input (fixed vector, independent of the implementation's library).
    private static let emptySHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    /// SHA-256 of "abc" (FIPS 180-2 test vector).
    private static let abcSHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    // MARK: - Manifest parsing

    @Test func parseManifestReadsPathSizeAndHash() throws {
        let json = """
        {"files": [
          {"path": "model.qpack", "size": 3, "sha256": "\(Self.abcSHA256)"},
          {"path": "store/layer_00.bin", "size": 0, "sha256": "\(Self.emptySHA256)"}
        ]}
        """

        let entries = try ManifestModelVerifier.parseManifest(Data(json.utf8))

        #expect(entries == [
            ManifestFileEntry(path: "model.qpack", size: 3, sha256: Self.abcSHA256),
            ManifestFileEntry(path: "store/layer_00.bin", size: 0, sha256: Self.emptySHA256),
        ])
    }

    @Test func parseManifestKeepsSizesBeyond32Bits() throws {
        // phone-store expert files are multi-GB: the size must not be narrowed.
        let json = #"{"files":[{"path":"store/layer_00.bin","size":20352447020,"sha256":"\#(Self.emptySHA256)"}]}"#

        let entries = try ManifestModelVerifier.parseManifest(Data(json.utf8))

        #expect(entries.map(\.size) == [20_352_447_020])
    }

    @Test(arguments: ["", "{", "not json", "[]", "null"])
    func parseManifestRejectsMalformedJSON(json: String) {
        #expect(throws: (any Error).self) {
            try ManifestModelVerifier.parseManifest(Data(json.utf8))
        }
    }

    @Test(arguments: ["{}", #"{"files":[]}"#, #"{"files":null}"#])
    func parseManifestRejectsMissingOrEmptyFileList(json: String) {
        #expect(throws: (any Error).self) {
            try ManifestModelVerifier.parseManifest(Data(json.utf8))
        }
    }

    @Test(arguments: [
        // Too short (63 chars).
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b85",
        // Too long (65 chars).
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b8555",
        // Uppercase mixed in.
        "E3B0C44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        // Not hex.
        "g3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "",
    ])
    func parseManifestRejectsInvalidHash(sha256: String) {
        let json = #"{"files":[{"path":"model.qpack","size":3,"sha256":"\#(sha256)"}]}"#
        #expect(throws: (any Error).self) {
            try ManifestModelVerifier.parseManifest(Data(json.utf8))
        }
    }

    @Test func parseManifestRejectsEmptyPath() {
        let json = #"{"files":[{"path":"","size":3,"sha256":"\#(Self.abcSHA256)"}]}"#
        #expect(throws: (any Error).self) {
            try ManifestModelVerifier.parseManifest(Data(json.utf8))
        }
    }

    @Test func parseManifestRejectsNegativeSize() {
        let json = #"{"files":[{"path":"model.qpack","size":-1,"sha256":"\#(Self.abcSHA256)"}]}"#
        #expect(throws: (any Error).self) {
            try ManifestModelVerifier.parseManifest(Data(json.utf8))
        }
    }

    @Test func parseManifestRejectsOneBadEntryAmongGoodOnes() {
        let json = """
        {"files": [
          {"path": "model.qpack", "size": 3, "sha256": "\(Self.abcSHA256)"},
          {"path": "store/layer_00.bin", "size": 0, "sha256": "short"}
        ]}
        """
        #expect(throws: (any Error).self) {
            try ManifestModelVerifier.parseManifest(Data(json.utf8))
        }
    }

    // MARK: - Verification

    @Test func verifyReturnsNoProblemsForCompleteSet() throws {
        try withModelDirectory { directory in
            let qpack = Data("qpack container bytes".utf8)
            let layer = Data([0, 1, 2, 3, 4, 5, 6, 7])
            try write(qpack, to: "model.qpack", in: directory)
            try write(layer, to: "store/layer_00.bin", in: directory)
            // Fixed vectors: expected values that do not come from CryptoKit.
            try write(Data(), to: "store/empty.bin", in: directory)
            try write(Data("abc".utf8), to: "store/abc.bin", in: directory)

            let entries = [
                entry("model.qpack", qpack),
                entry("store/layer_00.bin", layer),
                ManifestFileEntry(path: "store/empty.bin", size: 0, sha256: Self.emptySHA256),
                ManifestFileEntry(path: "store/abc.bin", size: 3, sha256: Self.abcSHA256),
            ]

            #expect(ManifestModelVerifier.verify(directory: directory, entries: entries) == [])
        }
    }

    @Test func verifyReportsMissingFile() throws {
        try withModelDirectory { directory in
            let qpack = Data("qpack".utf8)
            try write(qpack, to: "model.qpack", in: directory)
            let entries = [
                entry("model.qpack", qpack),
                entry("store/layer_00.bin", Data([1, 2, 3])),
            ]

            #expect(ManifestModelVerifier.verify(directory: directory, entries: entries) == [
                .missing(path: "store/layer_00.bin"),
            ])
        }
    }

    @Test func verifyReportsMissingWhenDirectoryDoesNotExist() {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ManifestVerifier-absent-\(UUID().uuidString)")
        let entries = [ManifestFileEntry(path: "model.qpack", size: 0, sha256: Self.emptySHA256)]

        #expect(ManifestModelVerifier.verify(directory: directory, entries: entries) == [
            .missing(path: "model.qpack"),
        ])
    }

    @Test func verifyReportsSizeMismatch() throws {
        try withModelDirectory { directory in
            let full = Data("0123456789".utf8)
            // Truncated download: the first 4 of 10 bytes.
            try write(Data(full.prefix(4)), to: "model.qpack", in: directory)

            #expect(ManifestModelVerifier.verify(directory: directory, entries: [entry("model.qpack", full)]) == [
                .sizeMismatch(path: "model.qpack", expected: 10, actual: 4),
            ])
        }
    }

    @Test func verifyReportsHashMismatchForSameSizeDifferentContent() throws {
        try withModelDirectory { directory in
            let expected = Data("0123456789".utf8)
            let corrupted = Data("0123456780".utf8)
            #expect(expected.count == corrupted.count)
            try write(corrupted, to: "model.qpack", in: directory)

            #expect(ManifestModelVerifier.verify(directory: directory, entries: [entry("model.qpack", expected)]) == [
                .hashMismatch(path: "model.qpack"),
            ])
        }
    }

    @Test func verifyChecksFilesInSubdirectories() throws {
        try withModelDirectory { directory in
            let layer = Data("layer zero".utf8)
            try write(layer, to: "store/layer_00.bin", in: directory)
            #expect(ManifestModelVerifier.verify(directory: directory, entries: [entry("store/layer_00.bin", layer)]) == [])

            // The same nested file, corrupted in place, is caught too.
            try write(Data("layer ZERO".utf8), to: "store/layer_00.bin", in: directory)
            #expect(ManifestModelVerifier.verify(directory: directory, entries: [entry("store/layer_00.bin", layer)]) == [
                .hashMismatch(path: "store/layer_00.bin"),
            ])
        }
    }

    @Test func verifyReportsOneProblemPerOffendingFile() throws {
        try withModelDirectory { directory in
            let good = Data("good".utf8)
            let short = Data("0123456789".utf8)
            let flipped = Data("abcdef".utf8)
            try write(good, to: "model.qpack", in: directory)
            try write(Data(short.prefix(9)), to: "store/layer_00.bin", in: directory)
            try write(Data("abcdeX".utf8), to: "store/layer_01.bin", in: directory)

            let problems = ManifestModelVerifier.verify(directory: directory, entries: [
                entry("model.qpack", good),
                entry("store/layer_00.bin", short),
                entry("store/layer_01.bin", flipped),
                entry("packed_experts/layer_03.bin", Data([9])),
            ])

            // Order is not part of the contract: compare as a set of problems.
            #expect(problems.count == 3)
            #expect(problems.contains(.sizeMismatch(path: "store/layer_00.bin", expected: 10, actual: 9)))
            #expect(problems.contains(.hashMismatch(path: "store/layer_01.bin")))
            #expect(problems.contains(.missing(path: "packed_experts/layer_03.bin")))
        }
    }

    @Test func verifyHashesFilesLargerThanOneReadChunk() throws {
        try withModelDirectory { directory in
            // 3 MiB + 1 byte of non-repeating-per-chunk content, so a streaming
            // reader that drops or repeats a chunk produces a different hash.
            var large = Data(capacity: 3 * 1_048_576 + 1)
            for index in 0..<(3 * 1_048_576 + 1) {
                large.append(UInt8(truncatingIfNeeded: index &* 31 &+ index / 65_521))
            }
            try write(large, to: "store/layer_00.bin", in: directory)

            #expect(ManifestModelVerifier.verify(directory: directory, entries: [entry("store/layer_00.bin", large)]) == [])

            var corrupted = large
            corrupted[corrupted.count - 1] ^= 0xff
            try write(corrupted, to: "store/layer_00.bin", in: directory)
            #expect(ManifestModelVerifier.verify(directory: directory, entries: [entry("store/layer_00.bin", large)]) == [
                .hashMismatch(path: "store/layer_00.bin"),
            ])
        }
    }

    // MARK: - Glob selection for streaming-MoE sets

    @Test func streamingGlobsSelectQpackAndExpertFiles() {
        let entries = [
            HubModelDownloader.SnapshotFile(path: "model.qpack", size: 100),
            HubModelDownloader.SnapshotFile(path: "store/layer_00.bin", size: 200),
            HubModelDownloader.SnapshotFile(path: "packed_experts/layer_03.bin", size: 300),
            HubModelDownloader.SnapshotFile(path: "config.json", size: 10),
            HubModelDownloader.SnapshotFile(path: "README.md", size: 7),
            HubModelDownloader.SnapshotFile(path: "docs/notes.md", size: 5),
            HubModelDownloader.SnapshotFile(path: "samples.zip", size: 999),
            HubModelDownloader.SnapshotFile(path: ".gitattributes", size: 3),
        ]

        let selected = HubModelDownloader.selectFiles(
            entries, globs: HubModelDownloader.globs + HubModelDownloader.streamingGlobs)

        #expect(selected.map(\.path) == [
            "model.qpack", "store/layer_00.bin", "packed_experts/layer_03.bin", "config.json",
        ])
        #expect(selected.reduce(0) { $0 + $1.size } == 610)
    }

    @Test func streamingGlobsAloneSelectOnlyQpackAndBin() {
        #expect(HubModelDownloader.streamingGlobs == ["*.qpack", "*.bin"])
        let entries = [
            HubModelDownloader.SnapshotFile(path: "model.qpack", size: 1),
            HubModelDownloader.SnapshotFile(path: "store/layer_00.bin", size: 1),
            HubModelDownloader.SnapshotFile(path: "config.json", size: 1),
            HubModelDownloader.SnapshotFile(path: "model.safetensors", size: 1),
            HubModelDownloader.SnapshotFile(path: "README.md", size: 1),
        ]

        let selected = HubModelDownloader.selectFiles(entries, globs: HubModelDownloader.streamingGlobs)

        #expect(selected.map(\.path) == ["model.qpack", "store/layer_00.bin"])
    }

    @Test func defaultSelectFilesIgnoresStreamingAndTemplateFiles() {
        // The existing MLX path must not start fetching 20GB-class expert files.
        #expect(HubModelDownloader.globs == ["*.safetensors", "*.json", "*.txt", "*.model", "*.tiktoken"])
        let entries = [
            HubModelDownloader.SnapshotFile(path: "model.safetensors", size: 100),
            HubModelDownloader.SnapshotFile(path: "config.json", size: 10),
            HubModelDownloader.SnapshotFile(path: "chat_template.jinja", size: 12),
            HubModelDownloader.SnapshotFile(path: "model.qpack", size: 1000),
            HubModelDownloader.SnapshotFile(path: "store/layer_00.bin", size: 2000),
            HubModelDownloader.SnapshotFile(path: "README.md", size: 7),
        ]

        let selected = HubModelDownloader.selectFiles(entries)

        #expect(selected.map(\.path) == ["model.safetensors", "config.json"])
        #expect(selected == HubModelDownloader.selectFiles(entries, globs: HubModelDownloader.globs))
    }

    // MARK: - Fixtures

    /// Expected entry computed with CryptoKit from the intended (uncorrupted) content.
    private func entry(_ path: String, _ content: Data) -> ManifestFileEntry {
        let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        return ManifestFileEntry(path: path, size: Int64(content.count), sha256: hash)
    }

    private func write(_ content: Data, to path: String, in directory: URL) throws {
        let url = directory.appending(path: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url)
    }

    private func withModelDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ManifestVerifier-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body(directory)
    }
}
