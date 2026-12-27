import Foundation
import Observation

/// Disk usage of the downloaded models (ADR-065). Pure file-system functions, so they are testable
/// with a temporary directory and can run off the main actor.
enum ModelStorage {
    /// A directory below `Models` that no current model uses, e.g. a former download source.
    struct Unknown: Identifiable, Equatable, Sendable {
        /// Relative to the base directory, e.g. "models/owner/name".
        let path: String
        let bytes: Int64

        var id: String { path }
        var name: String {
            path.hasPrefix("models/") ? String(path.dropFirst("models/".count)) : path
        }
    }

    struct Usage: Equatable, Sendable {
        /// Keyed by the path relative to the base directory.
        var knownBytes: [String: Int64]
        var irodoriBytes: Int64
        var unknown: [Unknown]
        /// nil when the system does not report it.
        var freeBytes: Int64?

        var totalBytes: Int64 {
            knownBytes.values.reduce(0, +) + irodoriBytes + unknown.reduce(0) { $0 + $1.bytes }
        }

        func bytes(ofRepo id: String) -> Int64 {
            knownBytes[ModelStorage.path(ofRepo: id)] ?? 0
        }

        var chibiBytes: Int64 { knownBytes[ModelStorage.chibiPath] ?? 0 }
    }

    /// The path is not an unknown directory strictly below the base directory.
    struct DeletionRefused: Error {}

    /// Same place as `IrodoriValidationAssets`, which keeps its directory private.
    static var irodoriDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "IrodoriValidation", directoryHint: .isDirectory)
    }

    /// Every download source of the app.
    static var knownPaths: Set<String> {
        let repos = MLXModelRegistry.all.map(\.id) + [PlamoModel.translate08B.repoID, BigModel.phoneSmall.repoID]
        return Set(repos.map(path(ofRepo:))).union([chibiPath])
    }

    /// chibi-tts and chibi-yomi share one directory beside `models` (`ChibiModelStore`).
    static let chibiPath = "chibi"

    /// Same layout as `HubModelDownloader.directory(ofRepo:at:)`.
    static func path(ofRepo id: String) -> String { "models/" + id }

    /// Walks gigabytes of files: runs on the generic executor, never on the main actor.
    @concurrent
    static func scan(base: URL, irodori: URL) async -> Usage {
        let known = knownPaths
        return Usage(
            knownBytes: Dictionary(uniqueKeysWithValues: known.map {
                ($0, allocatedBytes(at: base.appending(path: $0, directoryHint: .isDirectory)))
            }),
            irodoriBytes: allocatedBytes(at: irodori),
            unknown: unknownDirectories(in: base, known: known),
            freeBytes: DeviceProbes.freeDiskBytes())
    }

    /// Space the regular files below `directory` take on disk (hidden files included, links not
    /// followed); 0 when it does not exist.
    static func allocatedBytes(at directory: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true })
        else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Non-empty directories that belong to no known model: `models/<owner>/<name>`, an owner that
    /// holds only loose files, and anything beside `models`. Sorted by path.
    static func unknownDirectories(in base: URL, known: Set<String>) -> [Unknown] {
        var paths: [String] = []
        for top in subdirectories(of: base) {
            guard top == "models" else {
                paths.append(top)
                continue
            }
            for owner in subdirectories(of: base.appending(path: top)) {
                let ownerPath = "\(top)/\(owner)"
                let names = subdirectories(of: base.appending(path: ownerPath))
                paths += names.isEmpty ? [ownerPath] : names.map { "\(ownerPath)/\($0)" }
            }
        }
        return paths
            .filter { !overlaps($0, known: known) }
            .map { Unknown(path: $0, bytes: allocatedBytes(at: base.appending(path: $0, directoryHint: .isDirectory))) }
            .filter { $0.bytes > 0 }
            .sorted { $0.path < $1.path }
    }

    /// Deletes one unknown directory. Refuses everything that is not strictly below `base`, that is
    /// reached through a link, or that is, contains or lies inside a known model's directory.
    static func deleteUnknown(path: String, in base: URL, known: Set<String>) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              path != "models", !overlaps(path, known: known)
        else { throw DeletionRefused() }
        let target = base.appending(path: path, directoryHint: .isDirectory)
        // The target exists here, so both sides resolve the same way (/private/var on a device).
        guard isRealDirectory(target),
              plainPath(target.resolvingSymlinksInPath()) == plainPath(base.resolvingSymlinksInPath()) + "/" + path
        else { throw DeletionRefused() }
        try FileManager.default.removeItem(at: target)
    }

    static func sizeText(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 { return String(format: "%.1f GB", Double(bytes) / 1_000_000_000) }
        if bytes > 0, bytes < 1_000_000 { return "1 MB 未満" }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }

    /// True when the path is a known one, an ancestor of one, or inside one.
    private static func overlaps(_ path: String, known: Set<String>) -> Bool {
        known.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
    }

    private static func subdirectories(of directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return names.filter { isRealDirectory(directory.appending(path: $0)) }
    }

    /// A directory itself, not a link to one.
    private static func isRealDirectory(_ url: URL) -> Bool {
        // With a trailing slash the attributes would be those of a link's destination.
        let attributes = try? FileManager.default.attributesOfItem(atPath: plainPath(url))
        return (attributes?[.type] as? FileAttributeType) == .typeDirectory
    }

    /// The path without a trailing slash.
    private static func plainPath(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// The latest scan, shared by the Settings row and the model storage screen.
@MainActor
@Observable
final class ModelStorageMonitor {
    /// nil until the first scan has finished.
    private(set) var usage: ModelStorage.Usage?

    @ObservationIgnored private let base: URL
    @ObservationIgnored private let irodori: URL
    @ObservationIgnored private var latestScan = 0

    init(base: URL, irodori: URL = ModelStorage.irodoriDirectory) {
        self.base = base
        self.irodori = irodori
    }

    func refresh() async {
        latestScan += 1
        let scan = latestScan
        let result = await ModelStorage.scan(base: base, irodori: irodori)
        // An older scan may end after a newer one started: only the newest counts.
        if scan == latestScan { usage = result }
    }

    /// False when nothing was deleted.
    func delete(_ item: ModelStorage.Unknown) async -> Bool {
        let deleted: Bool
        do {
            try ModelStorage.deleteUnknown(path: item.path, in: base, known: ModelStorage.knownPaths)
            deleted = true
        } catch {
            deleted = false
        }
        await refresh()
        return deleted
    }
}
