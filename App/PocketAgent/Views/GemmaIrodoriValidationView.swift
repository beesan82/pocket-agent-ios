import Combine
import Foundation
import SwiftUI
import UIKit

struct GemmaIrodoriValidationView: View {
    let store: MLXModelStore
    let runtime: MLXRuntime
    let log: MeasurementLog

    @Environment(ModelDownloadFlow.self) private var flow

    #if !targetEnvironment(simulator)
    @State private var run = GemmaIrodoriValidationRun.shared
    @State private var assets = IrodoriValidationAssets.shared
    @State private var chibi = ChibiModelStore.shared
    @State private var prompt = GemmaIrodoriValidationView.presets[0].prompt
    @State private var speechEngine = GemmaSpeechEngine.default
    @State private var voice = GemmaIrodoriValidationRun.Voice.normal
    @State private var chibiVoice = ChibiVoice.yamato
    @State private var mode = GemmaIrodoriValidationMode.default(speech: .default)
    @State private var confirmIrodoriDelete = false
    @State private var confirmChibiDelete = false

    private static let presets = [
        (name: "朝の公園", prompt: "朝の公園の様子を日本語で5文にまとめてください。"),
        (name: "旅の案内", prompt: "初めて京都に行く人に、朝から夕方までの過ごし方を日本語で6文に分けて案内してください。"),
        (name: "短い物語", prompt: "雨の日に小さな猫が家を見つける話を、日本語で8文に分けて書いてください。"),
    ]

    private var gemma: MLXModelInfo { MLXModelRegistry.gemma4E2B }
    #endif

    var body: some View {
        Group {
            #if targetEnvironment(simulator)
            ContentUnavailableView(
                "実機のみ対応", systemImage: "iphone",
                description: Text("Gemma と Irodori の同時実行は iPhone 実機で検証できます。"))
            #else
            Form {
                gemmaSection
                chibiSection
                irodoriSection
                runSection
                measurementsSection
                if !run.output.isEmpty {
                    Section("生成テキスト") { Text(run.output).textSelection(.enabled) }
                }
                if !run.sentences.isEmpty {
                    Section("文ごとの読み上げ") {
                        ForEach(run.sentences) { sentence in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(sentence.text)
                                Text(sentence.state.rawValue).font(.subheadline)
                                LabeledContent("RTF", value: number(sentence.rtf))
                                LabeledContent("音声の長さ", value: number(sentence.audioSeconds, unit: "秒"))
                            }
                        }
                    }
                }
            }
            .task {
                store.refresh(gemma)
                assets.refresh()
                chibi.refresh()
            }
            .onChange(of: store.status(of: gemma)) { _, status in
                if status != .downloaded { run.leave() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                run.memoryWarning()
            }
            .onDisappear { run.leave() }
            .onAppLock { run.leave() }
            .confirmationDialog("Irodori INT8 を削除しますか？", isPresented: $confirmIrodoriDelete, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    Task {
                        await assets.delete {
                            await run.releaseModelsAndWait()
                        }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("Irodori のモデルファイルを端末から削除します。")
            }
            .confirmationDialog("chibi-tts を削除しますか？", isPresented: $confirmChibiDelete, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    Task {
                        await chibi.delete {
                            await run.releaseModelsAndWait()
                        }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("chibi-tts と chibi-yomi のモデルファイルを端末から削除します。")
            }
            #endif
        }
        .navigationTitle("Gemma + Irodori 同時実行検証")
        .navigationBarTitleDisplayMode(.inline)
    }

    #if !targetEnvironment(simulator)
    private var gemmaSection: some View {
        let status = store.status(of: gemma)
        return Section {
            Text("約 \(ModelDownloadFlow.megabytes(gemma.approxBytes))・\(gemma.license)")
                .font(.footnote)
            ModelStatusView(status: status)
            switch status {
            case .failed(let message) where message == MLXModelStore.gemmaDownloadFailedText:
                Button("再試行") { flow.prepareDownload(gemma) }
            case .interrupted:
                Button("再開") { flow.prepareDownload(gemma) }
            case .notDownloaded, .failed:
                Button("ダウンロード") { flow.prepareDownload(gemma) }
            case .downloading:
                Button("中断", role: .destructive) { flow.cancel(gemma) }
            case .downloaded:
                Button("削除", role: .destructive) { flow.pendingDelete = gemma }
            }
            if let message = flow.message { Text(message).font(.footnote) }
        } header: {
            Text(gemma.displayName)
        }
        .disabled(run.active)
    }

    private var irodoriSection: some View {
        Section {
            Text("約 1.46 GiB")
            if let progress = assets.progress {
                ProgressView(value: progress) {
                    Text(assets.cancelling ? "中断処理中" : "ダウンロード中 \(Int(progress * 100))%")
                }
                Button("中断", role: .destructive) { assets.cancelDownload() }
                    .disabled(assets.cancelling)
            } else if assets.busy {
                ProgressView("削除中")
            } else if assets.installedDirectory != nil {
                Text("ダウンロード済み")
                Button("削除", role: .destructive) { confirmIrodoriDelete = true }
            } else {
                if assets.partialBytes > 0 {
                    Text("ダウンロード途中（約\(memory(assets.partialBytes))）")
                } else {
                    Text("未ダウンロード")
                }
                Button(assets.canResumeDownload ? "再開" : "ダウンロード") { assets.startDownload() }
                if assets.partialBytes > 0 {
                    Button("一時ファイルを削除", role: .destructive) {
                        Task { await assets.discardPartial() }
                    }
                }
            }
            if let message = assets.message { Text(message).font(.footnote) }
        } header: {
            Text("Irodori TTS v5 INT8")
        } footer: {
            Text("SDK は Apache-2.0。モデルには元モデルの利用条件が適用されます。")
        }
        .disabled(run.active)
    }

    private var chibiSection: some View {
        Section {
            Text("約 \(memory(ChibiModelPins.totalBytes))")
            if chibi.busy {
                ProgressView("処理中")
                Button("中断", role: .destructive) { chibi.cancelDownload() }
            } else if chibi.installedDirectory != nil {
                Text("ダウンロード済み")
                Button("削除", role: .destructive) { confirmChibiDelete = true }
            } else {
                Text("未ダウンロード")
                Button("ダウンロード") { chibi.startDownload() }
            }
            if let message = chibi.message { Text(message).font(.footnote) }
        } header: {
            Text("chibi-tts / chibi-yomi（int4）")
        } footer: {
            Text("Apache-2.0。読み込む前にファイルのサイズと SHA-256 を照合します。")
        }
        .disabled(run.active)
    }

    private var runSection: some View {
        Section {
            Menu("プロンプトのプリセット") {
                ForEach(Self.presets.indices, id: \.self) { index in
                    Button(Self.presets[index].name) { prompt = Self.presets[index].prompt }
                }
            }
            .disabled(run.active)
            TextField("プロンプト", text: $prompt, axis: .vertical)
                .lineLimit(2...6)
                .disabled(run.active)
            Picker("音声エンジン", selection: $speechEngine) {
                ForEach(GemmaSpeechEngine.allCases) { engine in
                    Text(engine.label).tag(engine)
                }
            }
            .disabled(run.active)
            .onChange(of: speechEngine) { _, engine in mode = .default(speech: engine) }
            switch speechEngine {
            case .irodori:
                Picker("話し方", selection: $voice) {
                    ForEach(GemmaIrodoriValidationRun.Voice.allCases) { voice in
                        Text(voice.rawValue).tag(voice)
                    }
                }
                .disabled(run.active)
            case .chibi:
                Picker("声", selection: $chibiVoice) {
                    ForEach(ChibiVoice.allCases) { voice in
                        Text(voice.rawValue).tag(voice)
                    }
                }
                .disabled(run.active)
            }
            Picker("実行モード", selection: $mode) {
                ForEach(GemmaIrodoriValidationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .disabled(run.active)
            LabeledContent("選択中のモードの必要メモリ（見積もり）",
                           value: memory(mode.requiredBytes(speech: speechEngine)))
            Button("開始", action: start)
                .disabled(run.active || !speechReady ||
                          store.status(of: gemma) != .downloaded ||
                          prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("停止", role: .destructive) { run.stop() }
                .disabled(!run.active || run.stopping)
            Text(run.status).font(.subheadline)
            if !run.active, let stop = run.stopResult, stop.failure != nil {
                // The engine of the finished run, not the one now selected in the picker.
                Text(stop.phase.nextStep(speech: run.speechEngine ?? .irodori)).font(.footnote)
            }
        } header: {
            Text("実行")
        } footer: {
            Text("chibi-tts は生成中に最初の文から読み上げます（同時常駐）。Irodori は生成が終わってから読み上げます（段階実行）。開始時に、本線で読み込み済みの MLX モデルを解放します。")
        }
    }

    private var measurementsSection: some View {
        let values = run.measurements
        return Section("測定結果") {
            LabeledContent("測定時の実行モード", value: run.mode?.label ?? "—")
            LabeledContent("測定時の音声エンジン", value: run.speechEngine?.label ?? "—")
            LabeledContent("開始前の実測可用メモリ", value: memory(run.preflightAvailableBytes))
            LabeledContent("測定時の必要メモリ（見積もり）",
                           value: memory(run.mode?.requiredBytes(speech: run.speechEngine ?? .irodori)))
            if let stop = run.stopResult {
                LabeledContent("停止フェーズ", value: stop.phase.label(speech: run.speechEngine ?? .irodori))
                LabeledContent("停止理由コード", value: stop.reason.rawValue)
                if let failure = stop.failure {
                    LabeledContent("エラー", value: failure.screenText)
                        .textSelection(.enabled)
                }
                if stop.reason == .preflightInsufficient {
                    if run.mode == .concurrent {
                        Text("段階実行を選んで再試行してください。")
                    }
                    Text("他のアプリを閉じるか、端末を再起動してから再試行してください。")
                }
            }
            LabeledContent("Gemma ロード時間", value: number(values.load, unit: "秒"))
            LabeledContent("初回トークン出力まで", value: number(values.firstToken, unit: "秒"))
            LabeledContent("生成速度", value: number(values.tokensPerSecond, unit: "tok/s"))
            LabeledContent("生成トークン数", value: values.tokens.map { String($0) } ?? "—")
            LabeledContent("最初の文の確定まで", value: number(values.firstSegment, unit: "秒"))
            LabeledContent("生成完了まで", value: number(values.generationDone, unit: "秒"))
            if run.speechEngine != .chibi {
                LabeledContent("Irodori 初回ロード", value: number(values.firstLoad, unit: "秒"))
            }
            LabeledContent("最初の文の合成", value: number(values.firstSynthesis, unit: "秒"))
            LabeledContent("最初の再生開始まで", value: number(values.firstPlayback, unit: "秒"))
            LabeledContent("合成中のプロセス全体ピーク RAM", value: memory(values.processPeak))
            LabeledContent("MLX active memory 最大観測値", value: memory(values.mlxMax))
            LabeledContent("プロセスの利用可能メモリ 最小観測値", value: memory(run.memory.minimumAvailableBytes))
            LabeledContent("メモリ警告", value: run.mode == nil ? "—" : "\(run.memory.warningCount) 件")
            LabeledContent("警告によるキャッシュ解放", value: run.mode == nil ? "—" : "\(run.memory.cacheClearCount) 回")
            LabeledContent("初回合成開始後に生成チャンクを受信",
                           value: values.receivedChunkAfterSynthesisStarted ? "あり" :
                               (values.tokens == nil || run.active ? "—" : "なし"))
            if run.speechEngine == .chibi {
                LabeledContent("chibi ロード時間", value: number(values.speechLoad, unit: "秒"))
                LabeledContent("chibi ロード前の可用メモリ", value: memory(values.availableBeforeSpeechLoad))
                LabeledContent("chibi ロード後の可用メモリ", value: memory(values.availableAfterSpeechLoad))
                LabeledContent("読めずにスキップした文", value: values.skippedSentences.map { "\($0) 件" } ?? "—")
            }
        }
    }

    private var speechReady: Bool {
        switch speechEngine {
        case .irodori: !assets.busy && assets.installedDirectory != nil
        case .chibi: !chibi.busy && chibi.installedDirectory != nil
        }
    }

    private func start() {
        guard store.status(of: gemma) == .downloaded else { return }
        let speech: GemmaIrodoriValidationRun.SpeechSource
        switch speechEngine {
        case .irodori:
            guard !assets.busy, let directory = assets.installedDirectory else { return }
            speech = .irodori(directory: directory, voice: voice)
        case .chibi:
            guard !chibi.busy, let directory = chibi.installedDirectory else { return }
            speech = .chibi(directory: directory, voice: chibiVoice)
        }
        run.start(
            prompt: prompt, speech: speech, mode: mode,
            gemma: HubModelDownloader.directory(of: gemma, at: store.baseDirectory),
            runtime: runtime, log: log)
    }

    private func number(_ value: Double?, unit: String = "") -> String {
        guard let value else { return "—" }
        return String(format: "%.3f", value) + (unit.isEmpty ? "" : " " + unit)
    }

    private func memory<T: BinaryInteger>(_ bytes: T?) -> String {
        guard let bytes else { return "—" }
        return String(format: "%.1f MiB", Double(bytes) / 1_048_576)
    }
    #endif
}
