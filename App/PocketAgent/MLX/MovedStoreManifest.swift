import CryptoKit
import Foundation

/// The upstream `moved-store.json` of a prefetchable MoE store (ADR-055):
/// `{"profiles": {"<name>": {"parts": [{"path", "bytes", "sha256"}, ...]}}}`.
/// Converts one profile's parts into the entries `ManifestModelVerifier` checks,
/// with the same per-entry rules as `ManifestModelVerifier.parseManifest`.
enum MovedStoreManifest {
    enum ManifestError: Error, Equatable {
        case malformedJSON
        case profileNotFound(String)
        case noParts(profile: String)
        /// `index` is the position in "parts"; the entry itself is not echoed back.
        case emptyPath(index: Int)
        case negativeSize(index: Int)
        case invalidHash(index: Int)
    }

    /// One bad part rejects the whole profile: a partial list would verify a partial set.
    static func entries(from data: Data, profile: String) throws -> [ManifestFileEntry] {
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
        } catch {
            throw ManifestError.malformedJSON
        }
        guard let selected = manifest.profiles[profile] else {
            throw ManifestError.profileNotFound(profile)
        }
        guard !selected.parts.isEmpty else { throw ManifestError.noParts(profile: profile) }
        return try selected.parts.enumerated().map { index, part in
            guard !part.path.isEmpty else { throw ManifestError.emptyPath(index: index) }
            guard part.bytes >= 0 else { throw ManifestError.negativeSize(index: index) }
            guard isLowercaseHexDigest(part.sha256) else { throw ManifestError.invalidHash(index: index) }
            return ManifestFileEntry(path: part.path, size: part.bytes, sha256: part.sha256)
        }
    }

    /// Lowercase hex SHA-256 of the whole of `data` (the manifest is small).
    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isLowercaseHexDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
        }
    }

    // Only the keys used here are decoded; other top-level and per-part keys are ignored.
    private struct Manifest: Decodable {
        let profiles: [String: Profile]

        struct Profile: Decodable {
            let parts: [Part]
        }

        struct Part: Decodable {
            let path: String
            let bytes: Int64
            let sha256: String
        }
    }
}
