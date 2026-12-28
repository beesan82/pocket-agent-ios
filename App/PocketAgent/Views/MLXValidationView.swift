import PocketAgentCore
import SwiftUI
import UIKit

/// Measurement log, transcription accuracy check and the bilingual gate, on a real iPhone.
/// Fixed texts only; underlying errors are never shown.
struct MLXValidationView: View {
    let measurementLog: MeasurementLog
    let developer: DeveloperSettings
    let tokenStore: any CredentialStore

    /// Without the user's own words: the yardstick must not differ from one phone to the next (ADR-068).
    @State private var checkSpeech = SpeechCapture(userTerms: { [] })
    @State private var checkPassage: TranscriptionCheckPassage = .readingAloud
    @State private var checkTask: Task<Void, Never>?
    @State private var checkResult: TranscriptionCheckResult?
    @State private var checkTranscript: String?
    @State private var checkMessage: String?
    @State private var autoTask: Task<Void, Never>?
    @State private var autoRunningPassage: TranscriptionCheckPassage?
    @State private var autoResults: [TranscriptionCheckPassage: TranscriptionCheckResult] = [:]
    @State private var autoTranscripts: [TranscriptionCheckPassage: String] = [:]
    @State private var autoErrors: [TranscriptionCheckPassage: String] = [:]
    @State private var autoExperiment = false
    @State private var autoExperimentOutcomes: [TranscriptionCheckPassage: TranscriptionExperimentOutcome] = [:]
    // The term dictionary is adopted into the live path (ADR-047), so the check
    // defaults to the live-path configuration (dictionary ON); turning it off
    // still measures the raw recognition — the yardstick series.
    @State private var autoDictionary = true
    @State private var autoDictionaryOutcomes: [TranscriptionCheckPassage: TranscriptionDictionaryOutcome] = [:]
    @State private var eTask: Task<Void, Never>?
    @State private var eRunningPassage: ExperimentPassage?
    @State private var eResults: [ExperimentPassage: ExperimentCheckResult] = [:]
    @State private var eTranscripts: [ExperimentPassage: String] = [:]
    @State private var eErrors: [ExperimentPassage: String] = [:]
    @State private var eOutcomes: [ExperimentPassage: ExperimentDictionaryOutcome] = [:]
    @State private var copied = false
    @State private var confirmClear = false
    @State private var clearFailed = false
    @State private var confirmUpload = false
    @State private var uploading = false
    @State private var hasToken = false
    @State private var uploadMessage: String?
    @State private var uploadSucceeded = false

    var body: some View {
        Form {
            logSection
            transcriptionCheckSection
            BilingualGateSection(measurementLog: measurementLog)
        }
        .navigationTitle("MLX 検証")
        .task {
            hasToken = (try? tokenStore.readAPIKey())?.isEmpty == false
            await checkSpeech.refreshAvailability()
        }
        .onAppLock { if checkBusy { stopTranscriptionCheck() } }
        .onDisappear {
            checkTask?.cancel()
            checkTask = nil
            Task { await checkSpeech.stop() }
        }
    }

    // MARK: Log

    private var logSection: some View {
        let text = { measurementLog.render(deviceInfo: DeviceInfo.summary, appVersion: DeviceInfo.appVersion) }
        return Section {
            LabeledContent("記録数", value: "\(measurementLog.entries.count) 件")
            HStack {
                Button("ログをコピー") {
                    UIPasteboard.general.string = text()
                    copied = true
                }
                ShareLink(item: text()) { Text("共有") }
                Button("クリア", role: .destructive) { confirmClear = true }
            }
            .buttonStyle(.bordered)
            if copied {
                Text("コピーしました").font(.footnote).foregroundStyle(.secondary)
            }
            if clearFailed {
                Text("ログを削除できませんでした。もう一度お試しください。")
                    .font(.footnote).foregroundStyle(.red)
            }
            if developer.isEnabled {
                Button("GitHub に送信") { confirmUpload = true }
                    .buttonStyle(.bordered)
                    .disabled(uploading || !hasToken)
                if !hasToken {
                    Text("\(SettingsRow.developer.place)でトークンを保存してください")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if uploading { ProgressView("送信中…") }
                if let uploadMessage {
                    Text(uploadMessage).font(.footnote)
                        .foregroundStyle(uploadSucceeded ? Color.secondary : Color.red)
                }
            }
            ForEach(measurementLog.entries.suffix(5)) { entry in
                Text(entry.line)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        } header: {
            Text("測定ログ")
        } footer: {
            Text("コピーして、そのままチャットへ貼り付けてください。")
        }
        .confirmationDialog(
            "\(developer.repository) の非公開 Issue として送信します（\(measurementLog.entries.count) 行。測定値のみで、話した内容や要約の本文は含みません）",
            isPresented: $confirmUpload, titleVisibility: .visible
        ) {
            Button("送信") { Task { await uploadLog() } }
            Button("キャンセル", role: .cancel) {}
        }
        .confirmationDialog("ログを消去しますか？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("クリア", role: .destructive) {
                do {
                    try measurementLog.clear()
                    copied = false
                    clearFailed = false
                } catch {
                    clearFailed = true
                }
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    /// Only reachable from the confirmation dialog's 送信 button.
    private func uploadLog() async {
        guard !uploading, developer.isEnabled else { return }
        let stored: String?
        do {
            stored = try tokenStore.readAPIKey()
        } catch {
            uploadSucceeded = false
            uploadMessage = "トークンを読み出せませんでした"
            return
        }
        guard let token = stored, !token.isEmpty else {
            hasToken = false
            return
        }
        uploading = true
        uploadMessage = nil
        let log = measurementLog.render(deviceInfo: DeviceInfo.summary, appVersion: DeviceInfo.appVersion)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let title = "測定ログ \(formatter.string(from: Date())) \(Self.deviceModelID)"
        let outcome = await MeasurementUploader().upload(
            log: log, title: title, repository: developer.repository, token: token)
        uploading = false
        switch outcome {
        case let .created(number):
            uploadSucceeded = true
            uploadMessage = "送信しました（Issue #\(number)）"
            measurementLog.append("ログを送信しました（Issue #\(number)）")
        case let .failed(failure):
            uploadSucceeded = false
            uploadMessage = failure.userMessage
        }
    }

    private static var deviceModelID: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    // MARK: Transcription check

    private var checkBusy: Bool {
        switch checkSpeech.state {
        case .preparing, .recording, .finishing: true
        case .idle, .failed: false
        }
    }

    private var transcriptionCheckSection: some View {
        Section("文字起こし精度チェック") {
            LabeledContent("可否", value: checkSpeech.reason?.userMessage ?? "利用可能")
            if case let .failed(text) = checkSpeech.state {
                Text(text).font(.footnote).foregroundStyle(.red)
            }
            Picker("読み上げ文", selection: $checkPassage) {
                ForEach(TranscriptionCheckPassage.allCases, id: \.self) { passage in
                    Text(passage.label).tag(passage)
                }
            }
            .disabled(checkBusy || autoRunningPassage != nil)
            Text(checkPassage.text).font(.footnote).foregroundStyle(.secondary)
            if let checkMessage {
                Text(checkMessage).font(.footnote).foregroundStyle(.red)
            }
            if checkBusy {
                Button("停止", role: .destructive) { stopTranscriptionCheck() }
            } else {
                Button("録音") { startTranscriptionCheck() }
                    .disabled(autoRunningPassage != nil)
            }
            if checkSpeech.state == .recording, !checkSpeech.volatileText.isEmpty {
                Text(checkSpeech.volatileText).foregroundStyle(.secondary)
            }
            if let checkResult {
                LabeledContent("CER", value: String(format: "%.2f%%", checkResult.cer * 100))
            }
            if let checkTranscript {
                Text(checkTranscript).textSelection(.enabled)
            }
            Divider()
            if let autoRunningPassage {
                LabeledContent("自動チェック", value: "\(autoRunningPassage.label) を実行中…")
            } else {
                Button("自動チェック") { runAutoCheck() }
                    .disabled(checkBusy || eRunningPassage != nil)
            }
            Toggle("実験1 代替候補の選び直し", isOn: $autoExperiment)
                .disabled(checkBusy || autoRunningPassage != nil || eRunningPassage != nil)
            if autoExperiment {
                Text("ON のとき下の CER とテキストは選び直し適用後の値。実験OFF の CER・用語エラー数・候補ヒット数を並べて表示し、測定ログには両方の行（ON は alt=on 付き）を残す。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("用語辞書の後処理（本採用）", isOn: $autoDictionary)
                .disabled(checkBusy || autoRunningPassage != nil || eRunningPassage != nil)
            if autoDictionary {
                Text("用語辞書は単言語の実経路に本採用済み（ADR-047）。ON（既定）のとき下の CER とテキストは実経路と同じ辞書補正後の値（実験1 も ON のときは選び直しの上に重ねる）。OFF にすると生の認識結果を測れる（物差しの系列はそちらで維持）。辞書OFF の CER・用語エラー数・補正の発動回数を並べて表示し、測定ログには両方の行（ON は dict=on 付き）を残す。A・B で発動したら過剰補正の兆候。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(TranscriptionCheckPassage.allCases, id: \.self) { passage in
                if let result = autoResults[passage] {
                    LabeledContent("\(passage.label) CER", value: String(format: "%.2f%%", result.cer * 100))
                }
                if let error = autoErrors[passage] {
                    Text("\(passage.label): \(error)").font(.footnote).foregroundStyle(.red)
                }
                if let transcript = autoTranscripts[passage] {
                    Text(transcript).font(.footnote).textSelection(.enabled)
                }
                if let outcome = autoExperimentOutcomes[passage] {
                    LabeledContent("\(passage.label) 実験OFF CER", value: String(format: "%.2f%%", outcome.offResult.cer * 100))
                    LabeledContent("\(passage.label) 用語エラー", value: "OFF \(outcome.offTermErrorCount) → ON \(outcome.onTermErrorCount)")
                    LabeledContent("\(passage.label) 候補ヒット", value: "\(outcome.candidateTargetHits)")
                }
                if let outcome = autoDictionaryOutcomes[passage] {
                    LabeledContent("\(passage.label) 辞書OFF CER", value: String(format: "%.2f%%", outcome.offResult.cer * 100))
                    LabeledContent("\(passage.label) 用語エラー（辞書）", value: "OFF \(outcome.offTermErrorCount) → ON \(outcome.onTermErrorCount)")
                    LabeledContent("\(passage.label) 辞書発動", value: "\(outcome.correctionCount)")
                }
            }
            Divider()
            Text("実験系列 E（ADR-049）: 辞書を作るときに見ていない未見の文（E1・E2）と、過剰補正を誘う罠の文（E3）、長めの日常文（E4）、固有名詞とカタカナの多い文（E5）。A〜C の物差しとは別系列で、文面は凍結済み。以後の辞書変更では文面を変えず、E の CER と辞書発動件数だけを見る。表示の CER は辞書 ON（実経路と同じ標準構成）で、辞書OFF の CER・用語エラー数・発動回数を並べ、測定ログには両方の行（passage=E1…、ON は dict=on 付き）を残す。")
                .font(.footnote).foregroundStyle(.secondary)
            if let eRunningPassage {
                LabeledContent("実験系列 E", value: "\(eRunningPassage.label) を実行中…")
            } else {
                Button("実験系列 E を実行") { runExperimentCheck() }
                    .disabled(checkBusy || autoRunningPassage != nil)
            }
            ForEach(ExperimentPassage.allCases, id: \.self) { passage in
                if let result = eResults[passage] {
                    LabeledContent("\(passage.label) CER", value: String(format: "%.2f%%", result.cer * 100))
                }
                if let error = eErrors[passage] {
                    Text("\(passage.label): \(error)").font(.footnote).foregroundStyle(.red)
                }
                if let transcript = eTranscripts[passage] {
                    Text(transcript).font(.footnote).textSelection(.enabled)
                }
                if let outcome = eOutcomes[passage] {
                    LabeledContent("\(passage.label) 辞書OFF CER", value: String(format: "%.2f%%", outcome.offResult.cer * 100))
                    LabeledContent("\(passage.label) 用語エラー（辞書）", value: "OFF \(outcome.offTermErrorCount) → ON \(outcome.onTermErrorCount)")
                    if passage.isTrapPassage, outcome.correctionCount > 0 {
                        LabeledContent("\(passage.label) 辞書発動", value: "\(outcome.correctionCount)")
                            .foregroundStyle(.red)
                        Text("罠の文で辞書が発動しました（過剰補正）。E3 の合格条件は発動 0 です。")
                            .font(.footnote).foregroundStyle(.red)
                    } else {
                        LabeledContent("\(passage.label) 辞書発動", value: "\(outcome.correctionCount)")
                    }
                }
            }
        }
        .buttonStyle(.bordered)
    }

    /// No auto-stop: the user reads the whole passage and presses 停止.
    private func startTranscriptionCheck() {
        checkMessage = nil
        checkResult = nil
        checkTranscript = nil
        checkTask?.cancel()
        checkTask = Task {
            await checkSpeech.requestPermissions()
            do {
                try await checkSpeech.start()
            } catch {
                checkMessage = SpeechCapture.startFailedText
            }
            checkTask = nil
        }
    }

    /// Logs only the CER line; the transcript stays on screen and no audio is saved (ADR-026).
    private func stopTranscriptionCheck() {
        checkTask?.cancel()
        checkTask = nil
        let passage = checkPassage
        Task {
            await checkSpeech.stop()
            guard let result = TranscriptionCheck.evaluate(passage: passage, transcript: checkSpeech.finalText)
            else { return }
            checkResult = result
            checkTranscript = checkSpeech.finalText
            measurementLog.append(result.logLine)
        }
    }

    /// Runs the bundled synthesized passages (A→B→C) through the same recognizer settings
    /// and logs each score with a `src=synth` marker; the transcripts stay on screen (ADR-044).
    /// With the Experiment 1 switch on, each passage is recognized with the composed
    /// options instead and scored both ways (the standard line and the `alt=on` line
    /// are both logged, counts and CER only — ADR-026); the switch is the one
    /// sanctioned divergence from the live-path configuration, and it is visible here.
    /// The dictionary switch controls the term-dictionary comparison: the
    /// dictionary is adopted into the live path (ADR-047), so ON (the default)
    /// scores the text exactly as the live path finalizes it, and OFF scores
    /// the raw recognition — the yardstick series stays measurable. It scores
    /// the corrected text both ways (the ON line carries `dict=on` and the
    /// firing count), applied per final segment over the Experiment 1 selection
    /// when both switches are on, and over the standard text otherwise.
    /// Dictionary-only runs recognize with the standard configuration — the
    /// corrector needs no alternatives.
    private func runAutoCheck() {
        autoTask?.cancel()
        autoResults = [:]
        autoTranscripts = [:]
        autoErrors = [:]
        autoExperimentOutcomes = [:]
        autoDictionaryOutcomes = [:]
        let checker = TranscriptionAutoChecker()
        let experiment = autoExperiment
        let dictionary = autoDictionary
        autoTask = Task {
            for passage in TranscriptionCheckPassage.allCases {
                autoRunningPassage = passage
                do {
                    if experiment || dictionary {
                        let segments = try await checker.transcribeSegments(
                            passage: passage, alternatives: experiment)
                        var baseSegments = segments
                        var scored = false
                        if experiment {
                            if let outcome = TranscriptionExperiment.evaluate(passage: passage, segments: segments) {
                                autoExperimentOutcomes[passage] = outcome
                                autoResults[passage] = outcome.onResult
                                autoTranscripts[passage] = outcome.onTranscript
                                measurementLog.append(outcome.offLogLine)
                                measurementLog.append(outcome.onLogLine)
                                scored = true
                                baseSegments = segments.map {
                                    TranscriptionSegmentCandidates(
                                        text: AlternativeSelector.select(
                                            original: $0.text, alternatives: $0.alternatives).text,
                                        alternatives: [])
                                }
                            }
                        }
                        if dictionary {
                            if let outcome = TranscriptionExperiment.evaluateDictionary(
                                passage: passage, segments: baseSegments) {
                                autoDictionaryOutcomes[passage] = outcome
                                autoResults[passage] = outcome.onResult
                                autoTranscripts[passage] = outcome.onTranscript
                                if !experiment {
                                    measurementLog.append(outcome.offLogLine)
                                }
                                measurementLog.append(outcome.onLogLine)
                                scored = true
                            }
                        }
                        if !scored {
                            autoErrors[passage] = "採点できませんでした。"
                        }
                    } else {
                        let transcript = try await checker.transcribe(passage: passage)
                        autoTranscripts[passage] = transcript
                        if let result = TranscriptionCheck.evaluate(passage: passage, transcript: transcript, source: .synth) {
                            autoResults[passage] = result
                            measurementLog.append(result.logLine)
                        } else {
                            autoErrors[passage] = "採点できませんでした。"
                        }
                    }
                } catch let error as TranscriptionAutoCheckError {
                    autoErrors[passage] = error.userMessage
                } catch {
                    autoErrors[passage] = TranscriptionAutoCheckError.recognitionFailed.userMessage
                }
            }
            autoRunningPassage = nil
            autoTask = nil
        }
    }

    /// Runs the frozen experiment series E (E1→E5) through the standard
    /// configuration and scores each passage both ways under the term
    /// dictionary (ADR-049). Both journal lines are logged per passage
    /// (`passage=E1` ids, so the series never mixes with A–C); the
    /// transcripts stay on screen. The headline numbers are the CER pair
    /// and the dictionary firing count — on the trap passage E3 any firing
    /// is over-correction and is shown in red above.
    private func runExperimentCheck() {
        eTask?.cancel()
        eResults = [:]
        eTranscripts = [:]
        eErrors = [:]
        eOutcomes = [:]
        let checker = TranscriptionAutoChecker()
        eTask = Task {
            for passage in ExperimentPassage.allCases {
                eRunningPassage = passage
                do {
                    let segments = try await checker.transcribeSegments(
                        experimentPassage: passage, alternatives: false)
                    if let outcome = ExperimentCheck.evaluateDictionary(passage: passage, segments: segments) {
                        eOutcomes[passage] = outcome
                        eResults[passage] = outcome.onResult
                        eTranscripts[passage] = outcome.onTranscript
                        measurementLog.append(outcome.offLogLine)
                        measurementLog.append(outcome.onLogLine)
                    } else {
                        eErrors[passage] = "採点できませんでした。"
                    }
                } catch let error as TranscriptionAutoCheckError {
                    eErrors[passage] = error.userMessage
                } catch {
                    eErrors[passage] = TranscriptionAutoCheckError.recognitionFailed.userMessage
                }
            }
            eRunningPassage = nil
            eTask = nil
        }
    }
}
