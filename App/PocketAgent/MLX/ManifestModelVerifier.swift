import CryptoKit
import Foundation

/// One file of a streaming-MoE model set, as listed in its manifest.
struct ManifestFileEntry: Equatable, Sendable {
    let path: String
    let size: Int64
    let sha256: String
}

/// Spike S2 (ADR-054; results in docs/moe-streaming-spike-results-2026-12-05.md).
/// The store/.qpack files have no self-describing header, so
/// ModelFileValidator's structural checks cannot tell a complete set from a truncated
/// or corrupted one. The manifest's size and SHA-256 are the only evidence there is.
/// Never contacts the Hub, and never reads a whole file into memory.
enum ManifestModelVerifier {
    enum Problem: Equatable, Sendable {
        case missing(path: String)
        case sizeMismatch(path: String, expected: Int64, actual: Int64)
        case hashMismatch(path: String)
    }

    enum ManifestError: Error, Equatable {
        case malformedJSON
        case noFiles
        /// `index` is the position in "files"; the entry itself is not echoed back.
        case emptyPath(index: Int)
        case negativeSize(index: Int)
        case invalidHash(index: Int)
    }

    // Expert files are multi-GB: hash them in pieces of this size.
    private static let chunkBytes = 1_048_576

    /// Parses `{"files": [{"path": ..., "size": ..., "sha256": ...}, ...]}`.
    /// One bad entry rejects the whole manifest: a partial list would verify a partial set.
    static func parseManifest(_ data: Data) throws -> [ManifestFileEntry] {
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
        } catch {
            throw ManifestError.malformedJSON
        }
        guard !manifest.files.isEmpty else { throw ManifestError.noFiles }
        return try manifest.files.enumerated().map { index, file in
            guard !file.path.isEmpty else { throw ManifestError.emptyPath(index: index) }
            guard file.size >= 0 else { throw ManifestError.negativeSize(index: index) }
            guard isLowercaseHexDigest(file.sha256) else { throw ManifestError.invalidHash(index: index) }
            return ManifestFileEntry(path: file.path, size: file.size, sha256: file.sha256)
        }
    }

    /// At most one problem per entry, in entry order. The size is compared first,
    /// so a truncated download is reported without hashing gigabytes.
    static func verify(directory: URL, entries: [ManifestFileEntry]) -> [Problem] {
        entries.compactMap { problem(of: $0, in: directory) }
    }

    private static func problem(of entry: ManifestFileEntry, in directory: URL) -> Problem? {
        // A manifest must not make the verifier read outside the model directory.
        guard isContained(entry.path),
              let handle = regularFile(at: directory.appending(path: entry.path))
        else { return .missing(path: entry.path) }
        defer { try? handle.close() }

        guard let end = try? handle.seekToEnd(), (try? handle.seek(toOffset: 0)) != nil
        else { return .missing(path: entry.path) }
        let actual = Int64(clamping: end)
        guard actual == entry.size else {
            return .sizeMismatch(path: entry.path, expected: entry.size, actual: actual)
        }
        // An unreadable file is as unusable as a corrupted one.
        guard let digest = sha256Hex(of: handle), digest == entry.sha256 else {
            return .hashMismatch(path: entry.path)
        }
        return nil
    }

    private static func sha256Hex(of handle: FileHandle) -> String? {
        var hasher = SHA256()
        while true {
            // Each chunk is released before the next read, so memory stays at one chunk.
            let step: Bool? = autoreleasepool {
                guard let chunk = try? handle.read(upToCount: chunkBytes) else { return nil }
                guard !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }
            guard let more = step else { return nil }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isContained(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.contains("\\")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func isLowercaseHexDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
        }
    }

    // Symbolic links are not followed: a link is not a regular file here.
    private static func regularFile(at url: URL) -> FileHandle? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return nil }
        return try? FileHandle(forReadingFrom: url)
    }

    private struct Manifest: Decodable {
        let files: [File]

        struct File: Decodable {
            let path: String
            let size: Int64
            let sha256: String
        }
    }
}
