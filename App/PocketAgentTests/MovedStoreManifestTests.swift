import Foundation
import Testing
@testable import PocketAgent

/// Big-mode stage 1 (ADR-055): conversion of the upstream `moved-store.json`
/// (`profiles.<name>.parts[] = {path, bytes, sha256}`) into `ManifestFileEntry`.
/// Fixtures are inline JSON with fixed SHA-256 vectors; nothing touches the network.
struct MovedStoreManifestTests {
    /// SHA-256 of the empty input (fixed vector, independent of the implementation's library).
    private static let emptySHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    /// SHA-256 of "abc" (FIPS 180-2 test vector).
    private static let abcSHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    // MARK: - Conversion

    @Test func phoneSmallPartsBecomeEntriesInOrder() throws {
        let data = manifest(profiles: [
            "phone-small": [
                part("config.json", 3, Self.abcSHA256),
                part("store/layer_00.bin", 452_984_832, Self.emptySHA256),
                part("derived/router.linear_k2.q8.dmr1.efd45c78a56b.bin", 0, Self.emptySHA256),
            ],
            "mac": [
                part("resident.safetensors", 4_896_793_680, Self.emptySHA256),
            ],
        ])

        let entries = try MovedStoreManifest.entries(from: data, profile: "phone-small")

        #expect(entries == [
            ManifestFileEntry(path: "config.json", size: 3, sha256: Self.abcSHA256),
            ManifestFileEntry(path: "store/layer_00.bin", size: 452_984_832, sha256: Self.emptySHA256),
            ManifestFileEntry(
                path: "derived/router.linear_k2.q8.dmr1.efd45c78a56b.bin", size: 0, sha256: Self.emptySHA256),
        ])
    }

    @Test func otherProfileIsSelectedByName() throws {
        let data = manifest(profiles: [
            "phone-small": [part("config.json", 3, Self.abcSHA256)],
            "mac": [
                part("resident.safetensors", 4_896_793_680, Self.emptySHA256),
                part("config.json", 3, Self.abcSHA256),
            ],
        ])

        let entries = try MovedStoreManifest.entries(from: data, profile: "mac")

        // Sizes beyond 32 bits are kept as they are.
        #expect(entries == [
            ManifestFileEntry(path: "resident.safetensors", size: 4_896_793_680, sha256: Self.emptySHA256),
            ManifestFileEntry(path: "config.json", size: 3, sha256: Self.abcSHA256),
        ])
    }

    // MARK: - Errors

    @Test func missingProfileThrowsProfileNotFound() {
        let data = manifest(profiles: ["mac": [part("config.json", 3, Self.abcSHA256)]])

        #expect(throws: MovedStoreManifest.ManifestError.profileNotFound("phone-small")) {
            try MovedStoreManifest.entries(from: data, profile: "phone-small")
        }
    }

    @Test(arguments: ["", "{", "not json"])
    func malformedJSONThrows(json: String) {
        #expect(throws: MovedStoreManifest.ManifestError.malformedJSON) {
            try MovedStoreManifest.entries(from: Data(json.utf8), profile: "phone-small")
        }
    }

    @Test func emptyPartsThrowsNoParts() {
        let data = manifest(profiles: ["phone-small": []])

        #expect(throws: MovedStoreManifest.ManifestError.noParts(profile: "phone-small")) {
            try MovedStoreManifest.entries(from: data, profile: "phone-small")
        }
    }

    @Test func emptyPathThrowsWithIndex() {
        let data = manifest(profiles: [
            "phone-small": [part("config.json", 3, Self.abcSHA256), part("", 3, Self.abcSHA256)],
        ])

        #expect(throws: MovedStoreManifest.ManifestError.emptyPath(index: 1)) {
            try MovedStoreManifest.entries(from: data, profile: "phone-small")
        }
    }

    @Test func negativeSizeThrowsWithIndex() {
        let data = manifest(profiles: [
            "phone-small": [part("config.json", 3, Self.abcSHA256), part("store/layer_00.bin", -1, Self.abcSHA256)],
        ])

        #expect(throws: MovedStoreManifest.ManifestError.negativeSize(index: 1)) {
            try MovedStoreManifest.entries(from: data, profile: "phone-small")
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
    func invalidHashThrowsWithIndex(sha256: String) {
        let data = manifest(profiles: [
            "phone-small": [part("config.json", 3, Self.abcSHA256), part("store/layer_00.bin", 3, sha256)],
        ])

        #expect(throws: MovedStoreManifest.ManifestError.invalidHash(index: 1)) {
            try MovedStoreManifest.entries(from: data, profile: "phone-small")
        }
    }

    // MARK: - SHA-256

    @Test func sha256HexMatchesFixedVectors() {
        #expect(MovedStoreManifest.sha256Hex(of: Data()) == Self.emptySHA256)
        #expect(MovedStoreManifest.sha256Hex(of: Data("abc".utf8)) == Self.abcSHA256)
    }

    // MARK: - Fixtures

    private func part(_ path: String, _ bytes: Int64, _ sha256: String) -> String {
        #"{"path":"\#(path)","bytes":\#(bytes),"sha256":"\#(sha256)"}"#
    }

    /// Same top-level shape as the upstream manifest (format "moved-store", version "1.0").
    private func manifest(profiles: KeyValuePairs<String, [String]>) -> Data {
        let body = profiles
            .map { name, parts in #""\#(name)":{"parts":[\#(parts.joined(separator: ","))]}"# }
            .joined(separator: ",")
        let json = #"{"format":"moved-store","format_version":"1.0","profiles":{\#(body)}}"#
        return Data(json.utf8)
    }
}
