import Foundation
import Observation
#if !targetEnvironment(simulator)
import IrodoriTTSV5

@MainActor
@Observable
final class IrodoriValidationAssets {
    static let shared = IrodoriValidationAssets()
    static let downloadBytes: Int64 = 1_567_663_063

    private let directory = URL.applicationSupportDirectory.appending(path: "IrodoriValidation", directoryHint: .isDirectory)
    @ObservationIgnored private lazy var store = IrodoriV5ModelStore(directory: directory)
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var downloadID: UUID?

    private(set) var installedDirectory: URL?
    private(set) var partialBytes: UInt64 = 0
    private(set) var busy = false
    private(set) var progress: Double?
    private(set) var cancelling = false
    private(set) var message: String?
    private var downloadInterrupted = false

    var canResumeDownload: Bool {
        partialBytes > 0 || downloadInterrupted
    }

    func refresh() {
        guard !busy else { return }
        installedDirectory = store.installed(.int8)?.directory
        if installedDirectory != nil { downloadInterrupted = false }
        partialBytes = store.partialBytes(for: .int8)
    }

    func startDownload() {
        guard !busy, installedDirectory == nil else { return }
        refresh()
        guard installedDirectory == nil else { return }
        let remainingBytes = Self.downloadBytes - Int64(min(partialBytes, UInt64(Self.downloadBytes)))
        guard (DeviceProbes.freeDiskBytes() ?? 0) >= remainingBytes else {
            message = "Irodori の保存に必要な空き容量がありません。"
            return
        }
        let id = UUID()
        downloadID = id
        busy = true
        progress = 0
        downloadInterrupted = false
        message = nil
        let keepAwake = DownloadKeepAwake.shared
        keepAwake.acquire()
        operation = Task {
            defer {
                finishOperation()
                keepAwake.release()
            }
            do {
                try Task.checkCancellation()
                var folder = directory
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try Task.checkCancellation()
                _ = try await store.install(.int8) { [weak self] update in
                    // Transfer only the value used by the UI out of the SDK callback.
                    let fraction = update.fraction
                    Task { @MainActor in self?.updateProgress(fraction, id: id) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                downloadInterrupted = ModelDownloadInterruption.isResumable(error)
                message = downloadInterrupted
                    ? ModelDownloadInterruption.resumeWithReuseText
                    : "Irodori をダウンロードできませんでした。再試行時に取得済みのファイルがあれば、再利用して続きから進みます。Wi-Fi の利用をおすすめします。"
            }
        }
    }

    func cancelDownload() {
        guard downloadID != nil, !cancelling else { return }
        cancelling = true
        operation?.cancel()
    }

    func delete(after releaseModels: @MainActor () async -> Void) async {
        guard !busy, installedDirectory != nil else { return }
        busy = true
        message = nil
        defer { finishOperation() }
        await releaseModels()
        do {
            try await store.remove(.int8)
        } catch {
            message = "Irodori のモデルファイルを削除できませんでした。"
        }
    }

    func discardPartial() async {
        guard !busy, installedDirectory == nil, partialBytes > 0 else { return }
        busy = true
        message = nil
        defer { finishOperation() }
        do {
            try await store.discardPartial(.int8)
        } catch {
            message = "Irodori の一時ファイルを削除できませんでした。"
        }
    }

    private func updateProgress(_ fraction: Double?, id: UUID) {
        guard downloadID == id, !cancelling, let fraction, fraction.isFinite else { return }
        progress = max(progress ?? 0, min(fraction, 1))
    }

    private func finishOperation() {
        operation = nil
        downloadID = nil
        progress = nil
        cancelling = false
        busy = false
        refresh()
    }
}
#endif
