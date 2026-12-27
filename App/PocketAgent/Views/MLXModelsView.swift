import PocketAgentCore
import SwiftUI

/// Disk usage of every downloaded model in one place, and the only place to delete them (ADR-065).
/// The MLX download / delete flow is shared with Settings (`ModelDownloadFlow`).
struct MLXModelsView: View {
    let store: MLXModelStore
    let measurementLog: MeasurementLog

    /// Models outside `ModelDownloadFlow`, whose delete confirmation is presented here.
    private enum DeleteTarget {
        case plamo
        case chibi
        case irodori
        case big
        case unknown(ModelStorage.Unknown)
    }

    @Environment(ModelDownloadFlow.self) private var flow
    @Environment(PlamoModelStore.self) private var plamoStore
    /// Big mode is not connected to the app yet: made on appearance, only for its status and deletion.
    @State private var bigStore: BigModelStore?
    @State private var pendingDelete: DeleteTarget?
    @State private var message: String?
    @State private var cleanup: ModelCleanup.Report?
    @State private var chibi = ChibiModelStore.shared
    #if !targetEnvironment(simulator)
    @State private var irodori = IrodoriValidationAssets.shared
    @State private var validation = GemmaIrodoriValidationRun.shared
    #endif

    private var usage: ModelStorage.Usage? { flow.storage.usage }

    /// The validation run still holds Gemma and the speech model until it has ended.
    private var validationActive: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return validation.active
        #endif
    }

    var body: some View {
        List {
            Section {
                LabeledContent("合計", value: usage.map { ModelStorage.sizeText($0.totalBytes) } ?? "計算中…")
                    .font(.headline)
                LabeledContent("空き", value: freeText)
            } footer: {
                if let text = flow.message ?? message { Text(text) }
            }
            Section("モデル") {
                ForEach(MLXModelRegistry.all) { model in
                    mlxRow(model)
                }
                plamoRow
                chibiRow
                irodoriRow
                bigRow
            }
            if let unknown = usage?.unknown, !unknown.isEmpty {
                Section {
                    ForEach(unknown) { item in
                        row(item.name, bytes: item.bytes) {
                            Text("今のアプリでは使わないファイル").font(.subheadline).foregroundStyle(.secondary)
                        } actions: {
                            deleteButton(.unknown(item))
                        }
                    }
                } header: {
                    Text("その他")
                }
            }
            cleanupSection
        }
        .navigationTitle("モデル容量・管理")
        .navigationBarTitleDisplayMode(.inline)
        .refreshesModelStorage()
        .task {
            // Not only the selectable ones: Gemma is listed here too. Checking Gemma also removes
            // the files of its former source (ADR-062), so the usage is read again afterwards.
            for model in MLXModelRegistry.all { store.refresh(model) }
            plamoStore.refresh()
            bigStore = BigModelStore()
            chibi.refresh()
            cleanup = ModelCleanup.lastReport()
            #if !targetEnvironment(simulator)
            irodori.refresh()
            #endif
            await flow.storage.refresh()
        }
        .confirmationDialog(
            "モデルを削除しますか？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { target in
            Button("削除", role: .destructive) { Task { await delete(target) } }
            Button("キャンセル", role: .cancel) {}
        } message: { target in
            Text("\(name(of: target)) を端末から削除します。")
        }
    }

    private var freeText: String {
        guard let usage else { return "計算中…" }
        return usage.freeBytes.map(ModelStorage.sizeText) ?? "取得できません"
    }

    // MARK: Rows

    private func row(
        _ name: String, bytes: Int64?, @ViewBuilder status: () -> some View, @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.headline)
                Spacer()
                if let bytes, bytes > 0 {
                    Text(ModelStorage.sizeText(bytes)).monospacedDigit()
                }
            }
            HStack {
                status()
                Spacer()
                actions()
            }
            .buttonStyle(.bordered)
        }
    }

    private func deleteButton(_ target: DeleteTarget) -> some View {
        Button("削除", role: .destructive) { pendingDelete = target }
    }

    private var partialText: some View {
        Text("ダウンロード途中").font(.subheadline).foregroundStyle(.secondary)
    }

    private func mlxRow(_ model: MLXModelInfo) -> some View {
        let status = store.status(of: model)
        let bytes = usage?.bytes(ofRepo: model.id)
        let hasFiles = (bytes ?? 0) > 0
        return row(model.displayName, bytes: bytes) {
            VStack(alignment: .leading, spacing: 2) {
                if status == .notDownloaded, hasFiles { partialText } else { ModelStatusView(status: status) }
                if status != .downloaded {
                    Text("全体で約 \(ModelStorage.sizeText(model.approxBytes))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } actions: {
            switch status {
            case .downloading:
                Button("中断", role: .destructive) { flow.cancel(model) }
            case .downloaded:
                if MLXModelRegistry.selectable.contains(model) {
                    Button(store.selected == model ? "選択中" : "選択") { store.selected = model }
                        .disabled(store.selected == model)
                }
                mlxDeleteButton(model)
            case .interrupted:
                Button("再開") { flow.prepareDownload(model) }
                if hasFiles { mlxDeleteButton(model) }
            case .notDownloaded, .failed:
                Button("ダウンロード") { flow.prepareDownload(model) }
                if hasFiles { mlxDeleteButton(model) }
            }
        }
    }

    /// Confirmed by the dialog at the app root (`modelDownloadDialogs`).
    private func mlxDeleteButton(_ model: MLXModelInfo) -> some View {
        Button("削除", role: .destructive) {
            message = nil
            flow.pendingDelete = model
        }
        .disabled(model == MLXModelRegistry.gemma4E2B && validationActive)
    }

    private var plamoRow: some View {
        let status = plamoStore.status
        let bytes = usage?.bytes(ofRepo: plamoStore.model.repoID)
        let hasFiles = (bytes ?? 0) > 0
        return row(plamoStore.model.displayName, bytes: bytes) {
            VStack(alignment: .leading, spacing: 2) {
                if status == .notDownloaded, hasFiles { partialText } else { PlamoModelStatusView(status: status) }
                if status != .downloaded { sourceText("\(SettingsRow.model.place)の「翻訳エンジン」でダウンロードできます") }
            }
        } actions: {
            if case .downloading = status {
                EmptyView()
            } else if hasFiles || status == .downloaded {
                deleteButton(.plamo)
            }
        }
    }

    private func sourceText(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private var chibiRow: some View {
        let installed = chibi.installedDirectory != nil
        let bytes = usage?.chibiBytes
        let hasFiles = (bytes ?? 0) > 0
        return row("chibi-tts", bytes: bytes) {
            VStack(alignment: .leading, spacing: 2) {
                if chibi.busy {
                    ProgressView("処理中")
                } else if installed {
                    Text("ダウンロード済み").font(.subheadline)
                } else if hasFiles {
                    partialText
                } else {
                    Text("未ダウンロード").font(.subheadline)
                }
                if !installed { sourceText("\(SettingsRow.voice.place)でダウンロードできます") }
                if let text = chibi.message { sourceText(text) }
            }
        } actions: {
            if !chibi.busy, installed || hasFiles {
                deleteButton(.chibi).disabled(validationActive)
            }
        }
    }

    /// The trace of the one-time cleanup (ADR-066). Hidden when it had nothing to do.
    @ViewBuilder
    private var cleanupSection: some View {
        if let cleanup, !(cleanup.removed.isEmpty && cleanup.failed.isEmpty) {
            Section {
                LabeledContent("空いた容量", value: ModelStorage.sizeText(cleanup.freedBytes))
                cleanupRows(cleanup.removed, result: "削除")
                cleanupRows(cleanup.failed, result: "削除できず")
                cleanupRows(cleanup.kept, result: "残した")
            } header: {
                Text("使っていないモデルの自動削除")
            } footer: {
                Text("\(cleanup.at.formatted(date: .abbreviated, time: .shortened)) に1回だけ実行しました。以後は自動で削除しません。削除したモデルは、もう一度ダウンロードすれば使えます。")
            }
        }
    }

    private func cleanupRows(_ items: [ModelCleanup.Report.Item], result: String) -> some View {
        // Several leftovers may share the id "other", so the position identifies a row.
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            LabeledContent(
                ModelCleanup.displayName(ofID: item.id), value: "\(result) \(ModelStorage.sizeText(item.bytes))")
        }
    }

    @ViewBuilder
    private var irodoriRow: some View {
        #if targetEnvironment(simulator)
        EmptyView()
        #else
        let installed = irodori.installedDirectory != nil
        let partial = irodori.partialBytes > 0
        row("Irodori TTS v5 INT8", bytes: usage?.irodoriBytes) {
            VStack(alignment: .leading, spacing: 2) {
                if let progress = irodori.progress {
                    ProgressView(value: progress) {
                        Text("ダウンロード中 \(Int(progress * 100))%").font(.subheadline)
                    }
                } else if irodori.busy {
                    ProgressView("削除中")
                } else if installed {
                    Text("ダウンロード済み").font(.subheadline)
                } else if partial {
                    partialText
                } else {
                    Text("未ダウンロード").font(.subheadline)
                }
                if !installed {
                    sourceText("\(SettingsRow.developer.place)で開発者モードをオンにすると、「\(ValidationEntry.gemmaIrodori.title)」からダウンロードできます")
                }
                if let text = irodori.message { sourceText(text) }
            }
        } actions: {
            if !irodori.busy, installed || partial {
                deleteButton(.irodori).disabled(validationActive)
            }
        }
        #endif
    }

    /// Shown only when something was downloaded: the app has no download entry for it yet.
    @ViewBuilder
    private var bigRow: some View {
        if let bigStore, let bytes = usage?.bytes(ofRepo: bigStore.model.repoID), bytes > 0 {
            row(bigStore.model.displayName, bytes: bytes) {
                if bigStore.status == .downloaded {
                    Text("ダウンロード済み").font(.subheadline)
                } else {
                    partialText
                }
            } actions: {
                deleteButton(.big)
            }
        }
    }

    // MARK: Deletion

    private func name(of target: DeleteTarget) -> String {
        switch target {
        case .plamo: plamoStore.model.displayName
        case .chibi: "chibi-tts"
        case .irodori: "Irodori TTS v5 INT8"
        case .big: BigModel.phoneSmall.displayName
        case let .unknown(item): item.name
        }
    }

    /// Only reachable from the confirmation dialog's 削除 button.
    private func delete(_ target: DeleteTarget) async {
        flow.message = nil
        message = nil
        switch target {
        case .plamo:
            plamoStore.delete()
            if plamoStore.isDeletionPending {
                message = "ダウンロードの書き込み終了を待ってモデルを削除します。"
                await plamoStore.waitForDownload()
            }
            if case .failed = plamoStore.status {
                finish("PLaMo モデル", deleted: false)
            } else {
                finish("PLaMo モデル", deleted: true)
            }
        case .chibi:
            await chibi.delete {
                #if !targetEnvironment(simulator)
                await validation.releaseModelsAndWait()
                #endif
            }
            // A failure is explained by the row itself (`chibi.message`).
            measurementLog.append(chibi.message == nil ? "chibi モデル削除" : "chibi モデル削除失敗")
        case .irodori:
            await deleteIrodori()
        case .big:
            guard let bigStore else { return }
            bigStore.delete()
            finish("大物モードのモデル", deleted: bigStore.status == .notDownloaded)
        case let .unknown(item):
            // The name of a leftover directory is not logged, only its size.
            let deleted = await flow.storage.delete(item)
            finish("その他のモデル（\(ModelStorage.sizeText(item.bytes))）", deleted: deleted)
        }
        await flow.storage.refresh()
    }

    private func finish(_ logName: String, deleted: Bool) {
        message = deleted ? nil : MLXModelStore.deleteFailedText
        measurementLog.append(logName + (deleted ? "削除" : "削除失敗"))
    }

    private func deleteIrodori() async {
        #if !targetEnvironment(simulator)
        if irodori.installedDirectory != nil {
            await irodori.delete { await validation.releaseModelsAndWait() }
        } else {
            await irodori.discardPartial()
        }
        // A failure is explained by the row itself (`irodori.message`).
        measurementLog.append(irodori.message == nil ? "Irodori モデル削除" : "Irodori モデル削除失敗")
        #endif
    }
}

/// Reads the disk usage again on appearance and whenever a download starts or ends.
private struct ModelStorageRefresh: ViewModifier {
    @Environment(ModelDownloadFlow.self) private var flow
    @Environment(PlamoModelStore.self) private var plamoStore

    /// Which sources are writing; progress values are left out so they do not trigger scans.
    private var writing: [Bool] {
        var flags = flow.statusSnapshot.map { status in
            if case .downloading = status { true } else { false }
        }
        if case .downloading = plamoStore.status { flags.append(true) } else { flags.append(false) }
        flags.append(ChibiModelStore.shared.busy)
        #if !targetEnvironment(simulator)
        flags.append(IrodoriValidationAssets.shared.busy)
        #endif
        return flags
    }

    func body(content: Content) -> some View {
        content.task(id: writing) { await flow.storage.refresh() }
    }
}

extension View {
    func refreshesModelStorage() -> some View {
        modifier(ModelStorageRefresh())
    }
}
