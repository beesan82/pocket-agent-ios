import Foundation
import PocketAgentCore

/// Removes, once per install, the trial models that are no longer in use (ADR-066).
/// Every deletion goes through `ModelStorage.deleteUnknown`, so nothing outside `Models` and the one
/// Irodori directory can be touched. Every removed model can be downloaded again.
enum ModelCleanup {
    /// What the run did. Holds known model ids and sizes only, never the name of an unknown directory.
    struct Report: Codable, Equatable, Sendable {
        struct Item: Codable, Equatable, Sendable {
            let id: String
            let bytes: Int64
        }

        let at: Date
        var removed: [Item] = []
        /// Could not be deleted. Not tried again: the storage screen still lists and deletes them.
        var failed: [Item] = []
        var kept: [Item] = []

        var freedBytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }

        /// Numbers, codes and known model ids only (ADR-026).
        var logLine: String {
            func fields(_ name: String, _ items: [Item]) -> [String] {
                items.map { "\(name)[\($0.id)]=\($0.bytes)" }
            }
            let counts = [
                "model.cleanup", "freed_bytes=\(freedBytes)",
                "removed=\(removed.count)", "failed=\(failed.count)", "kept=\(kept.count)",
            ]
            return (counts + fields("removed", removed) + fields("failed", failed) + fields("kept", kept))
                .joined(separator: " ")
        }
    }

    static let doneKey = "pocketagent.modelCleanup.adr066.done"
    static let reportKey = "pocketagent.modelCleanup.adr066.report"

    static let irodoriID = "irodori"
    static let otherID = "other"

    /// The directories to keep, relative to `Models`. Everything else there is removed.
    static func keptPaths(
        selectedModelID: String?, translation: TranslationEngineChoice, bigModelComplete: Bool
    ) -> Set<String> {
        // The default is kept next to the selection: the app falls back to it.
        var repos = [MLXModelRegistry.default.id, MLXModelRegistry.gemma4E2B.id]
        if let selected = MLXModelRegistry.selectable.first(where: { $0.id == selectedModelID }) {
            repos.append(selected.id)
        }
        if translation == .plamo { repos.append(PlamoModel.translate08B.repoID) }
        // Only a partial set is a leftover; a verified one took a 20 GB download the user asked for.
        if bigModelComplete { repos.append(BigModel.phoneSmall.repoID) }
        return Set(repos.map(ModelStorage.path(ofRepo:))).union([ModelStorage.chibiPath])
    }

    /// Deletes everything except `keep`, plus the Irodori directory.
    static func clean(base: URL, irodori: URL, keep: Set<String>, now: Date) -> Report {
        var report = Report(at: now)

        func delete(_ path: String, in directory: URL, known: Set<String>, item: Report.Item) {
            do {
                try ModelStorage.deleteUnknown(path: path, in: directory, known: known)
                report.removed.append(item)
            } catch {
                report.failed.append(item)
            }
        }

        // With `keep` as the known set, the unselected models are listed like any other leftover.
        for leftover in ModelStorage.unknownDirectories(in: base, known: keep) {
            delete(leftover.path, in: base, known: keep, item: .init(id: id(ofPath: leftover.path), bytes: leftover.bytes))
        }
        let irodoriBytes = ModelStorage.allocatedBytes(at: irodori)
        if irodoriBytes > 0 {
            delete(irodori.lastPathComponent, in: irodori.deletingLastPathComponent(), known: [],
                   item: .init(id: irodoriID, bytes: irodoriBytes))
        }

        report.kept = keep.sorted().compactMap { path in
            let bytes = ModelStorage.allocatedBytes(at: base.appending(path: path, directoryHint: .isDirectory))
            return bytes > 0 ? Report.Item(id: id(ofPath: path), bytes: bytes) : nil
        }
        return report
    }

    /// Runs at most once per install and returns nil from then on, so a model downloaded again later
    /// (Irodori included) stays. The flag is set before anything is deleted: an interrupted run is
    /// not repeated either.
    @MainActor
    static func runOnce(
        defaults: UserDefaults = .standard,
        base: URL = MLXModelStore.baseDirectory,
        irodori: URL = ModelStorage.irodoriDirectory,
        log: MeasurementLog,
        now: Date = Date()
    ) -> Report? {
        guard !defaults.bool(forKey: doneKey) else { return nil }
        defaults.set(true, forKey: doneKey)

        let keep = keptPaths(
            selectedModelID: defaults.string(forKey: MLXModelStore.selectedModelKey),
            translation: defaults.string(forKey: TranslationEngineChoice.storageKey)
                .flatMap(TranslationEngineChoice.init(rawValue:)) ?? .apple,
            bigModelComplete: BigModelStore(baseDirectory: base).status == .downloaded)
        let report = clean(base: base, irodori: irodori, keep: keep, now: now)

        // Kept apart from the measurement log, which the user can clear.
        if let data = try? JSONEncoder().encode(report) { defaults.set(data, forKey: reportKey) }
        log.append(report.logLine)
        return report
    }

    /// The report of the one run, for the storage screen; nil before it.
    static func lastReport(defaults: UserDefaults = .standard) -> Report? {
        defaults.data(forKey: reportKey).flatMap { try? JSONDecoder().decode(Report.self, from: $0) }
    }

    static func displayName(ofID id: String) -> String {
        switch id {
        case irodoriID: "Irodori TTS v5 INT8"
        case ModelStorage.chibiPath: "chibi-tts"
        case PlamoModel.translate08B.repoID: PlamoModel.translate08B.displayName
        case BigModel.phoneSmall.repoID: BigModel.phoneSmall.displayName
        default: MLXModelRegistry.model(id: id)?.displayName ?? "その他"
        }
    }

    private static func id(ofPath path: String) -> String {
        guard ModelStorage.knownPaths.contains(path) else { return otherID }
        return path.hasPrefix("models/") ? String(path.dropFirst("models/".count)) : path
    }
}
