import PocketAgentCore
import SwiftData
import SwiftUI

/// Owns the `ChatSession` for one opened conversation.
struct ChatView: View {
    let conversation: ConversationRecord
    let settings: ModelSettings
    let credentials: any CredentialStore
    let availability: any ModelAvailabilityChecking
    let journal: any JournalStore
    let mlxStore: MLXModelStore
    let mlxRuntime: MLXRuntime
    let measurementLog: MeasurementLog
    let settingsView: SettingsView

    @Environment(\.modelContext) private var modelContext
    @State private var session: ChatSession?
    @State private var broker = ApprovalBroker()

    var body: some View {
        Group {
            if let session {
                ChatContent(
                    session: session, broker: broker, settings: settings, mlxStore: mlxStore,
                    mlxRuntime: mlxRuntime, measurementLog: measurementLog, settingsView: settingsView)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard session == nil else { return }
            session = ChatSession(
                conversation: conversation,
                repository: ConversationRepository(context: modelContext),
                notes: JournalNoteStore(journal: journal),
                journal: journal,
                settings: settings,
                broker: broker,
                resolve: ChatSession.liveResolver(
                    credentials: credentials, availability: availability, settings: settings),
                onDevice: LiveOnDeviceModelAccess(store: mlxStore, runtime: mlxRuntime, availability: availability),
                readAloud: ReadAloudController.shared,
                log: { measurementLog.append($0) })
        }
        .stopsJournalGeneration(runtime: mlxRuntime, stop: {
            // Only the downloaded model is affected by an MLX unload or backgrounding.
            if settings.choice == .mlxLocal { session?.stop() }
        })
        .onDisappear { session?.stop() }
    }
}

private struct ChatContent: View {
    let session: ChatSession
    let broker: ApprovalBroker
    let settings: ModelSettings
    let mlxStore: MLXModelStore
    let mlxRuntime: MLXRuntime
    let measurementLog: MeasurementLog
    let settingsView: SettingsView

    @State private var input = ""
    @FocusState private var inputFocused: Bool
    @State private var speech = SpeechCapture()
    @State private var speechMessage: String?
    @State private var confirmInstall = false

    private var isRunning: Bool { session.isBusy }

    private static let bottomID = "chat-bottom"

    /// The downloaded model is not on the device (checked before sending, or the send just failed on it).
    private var needsModelDownload: Bool {
        guard settings.choice == .mlxLocal else { return false }
        if session.lastFailureReason == .modelNotDownloaded {
            return true
        }
        return JournalModelAccess.reason(store: mlxStore, runtime: mlxRuntime) == .modelNotDownloaded
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(session.turns.enumerated()), id: \.offset) { index, turn in
                        VStack(alignment: .leading, spacing: 6) {
                            TurnRow(turn: turn) {
                                ReadAloudController.shared.speak(text: $0, voice: settings.readAloudVoice)
                            }
                            if let reference = session.lastJournalReference,
                               reference.assistantTurnIndex == index {
                                DisclosureGroup("自動参照した日誌") {
                                    Text(reference.text ?? "自動参照した日誌はありません")
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(.footnote)
                                .padding(10)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .id(index)
                    }
                    if !session.streamingText.isEmpty {
                        // Not saved yet, so no reply actions.
                        AssistantBubble(text: session.streamingText)
                    }
                    if session.status == .loadingModel {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("モデルを読み込み中…")
                        }
                        .foregroundStyle(.secondary)
                    } else if isRunning && session.streamingText.isEmpty {
                        ProgressView("応答を待っています")
                    }
                    if case let .failed(message) = session.status {
                        Text(message).foregroundStyle(.red)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.turns.count) {
                withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: session.streamingText) {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
        .safeAreaInset(edge: .bottom) { inputBar }
        .task { await speech.refreshAvailability() }
        .confirmationDialog(
            "日本語の音声認識データをダウンロードしますか？（通信が発生します）",
            isPresented: $confirmInstall, titleVisibility: .visible
        ) {
            Button("ダウンロード") { installAssets() }
            Button("キャンセル", role: .cancel) {}
        }
        .onDisappear { stopRecording() }
        // A recording that fails on its own (e.g. an interruption) keeps what was recognized so far.
        .onChange(of: speech.state) { old, new in
            if case .failed = new, old == .recording { applyRecognized() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完了") { inputFocused = false }
            }
        }
        // The setter is a no-op: ApprovalSheet denies its own request by id when it disappears,
        // so closing one sheet can never deny a successor request.
        .sheet(item: Binding(get: { broker.pending }, set: { _ in })) { request in
            ApprovalSheet(request: request, broker: broker).id(request.id)
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settings.choice.displayName).font(.caption).foregroundStyle(.secondary)
            ReadAloudStatusView(
                needsModel: settings.readsReplies, store: mlxStore, runtime: mlxRuntime,
                measurementLog: measurementLog)
            if session.isToolSupportLimited {
                Text(ToolCapabilityTracker.limitedMessage).font(.caption).foregroundStyle(.orange)
            }
            if settings.choice == .claude {
                Text("Claude選択中: 入力・直近の会話・保存済みメモと、質問に関係する日誌・会議の内容はAnthropicへ送信されます")
                    .font(.caption).foregroundStyle(.orange)
            }
            if settings.choice == .mlxLocal {
                Text("ダウンロードモデル（端末内）: 外部へ送信しません")
                    .font(.caption).foregroundStyle(.secondary)
                if needsModelDownload {
                    NavigationLink("設定でダウンロードする") { settingsView }
                        .font(.footnote)
                }
                if mlxRuntime.state == .unloadedForMemory {
                    JournalModelStatusView(store: mlxStore, runtime: mlxRuntime, measurementLog: measurementLog)
                }
            }
            voiceStatus
            HStack(alignment: .bottom) {
                micButton
                TextField("メッセージ", text: $input, axis: .vertical)
                    .lineLimit(1...8)
                    .textFieldStyle(.roundedBorder)
                    .focused($inputFocused)
                    .disabled(isRecordingBusy)
                if isRunning {
                    Button("停止", role: .destructive) { session.stop() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("送信", systemImage: "arrow.up.circle.fill") { send() }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("送信")
                        .font(.title)
                        .disabled(isRecordingBusy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding()
        .background(.bar)
    }

    // MARK: Voice input (same on-device transcription as the journal)

    private var isRecordingBusy: Bool {
        switch speech.state {
        case .preparing, .recording, .finishing: true
        case .idle, .failed: false
        }
    }

    @ViewBuilder
    private var voiceStatus: some View {
        if let reason = speech.reason, !isRecordingBusy {
            HStack {
                Text(reason.userMessage).font(.caption).foregroundStyle(.secondary)
                switch reason {
                case .assetsNotInstalled, .languageAssetsNotInstalled:
                    Button("音声データを入手") { confirmInstall = true }.font(.caption)
                case .permissionDenied:
                    Button("マイクと音声認識を許可") { Task { await speech.requestPermissions() } }.font(.caption)
                case .moduleUnavailable, .japaneseUnsupported, .languageUnsupported:
                    EmptyView()
                }
            }
        }
        if case let .failed(text) = speech.state {
            Text(text).font(.caption).foregroundStyle(.red)
        }
        if let speechMessage {
            Text(speechMessage).font(.caption).foregroundStyle(.red)
        }
        if isRecordingBusy {
            // Final text dark, the tentative tail light.
            Text("\(speech.finalText)\(Text(speech.volatileText).foregroundStyle(.secondary))")
                .font(.callout)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var micButton: some View {
        switch speech.state {
        case .recording:
            Button { stopRecording() } label: {
                Image(systemName: "stop.circle.fill").font(.title)
            }
            .tint(.red)
            .accessibilityLabel("音声入力を停止")
        case .preparing, .finishing:
            ProgressView().frame(width: 34, height: 34)
                .accessibilityLabel("音声入力を準備中")
        case .idle, .failed:
            Button { startRecording() } label: {
                Image(systemName: "mic.circle.fill").font(.title)
            }
            .disabled(speech.reason != nil || isRunning)
            .accessibilityLabel("音声入力")
            .accessibilityHint(speech.reason?.userMessage ?? "")
        }
    }

    private func startRecording() {
        inputFocused = false
        speechMessage = nil
        Task {
            do {
                try await speech.start()
            } catch {
                speechMessage = SpeechCapture.startFailedText
            }
        }
    }

    /// What was recognized goes into the field for editing; nothing is sent automatically.
    private func stopRecording() {
        guard isRecordingBusy else { return }
        let wasRecording = speech.state == .recording
        Task {
            await speech.stop()
            guard wasRecording else { return }  // stopped while preparing: nothing was recorded
            applyRecognized()
        }
    }

    /// Fills the field from what was recognized (also after a failure, which shows its own message).
    private func applyRecognized() {
        var failed = false
        if case .failed = speech.state { failed = true }
        let outcome = ChatVoiceInput.afterStop(existing: input, recognized: speech.finalText, failed: failed)
        input = outcome.input
        speechMessage = outcome.message
    }

    private func installAssets() {
        Task {
            do {
                try await speech.installAssets()
                speechMessage = nil
            } catch {
                speechMessage = SpeechCapture.installFailedText
            }
        }
    }

    private func send() {
        let before = session.turns.count
        session.send(input)
        // Keep the text only when nothing was stored (e.g. a save failure).
        if session.turns.count > before { input = "" }
    }
}

private struct TurnRow: View {
    let turn: ChatTurn
    let onReadAloud: (String) -> Void

    var body: some View {
        switch turn.role {
        case .user:
            Text(turn.text)
                .textSelection(.enabled)
                .padding(10)
                .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            AssistantBubble(text: turn.text, onReadAloud: onReadAloud)
        }
    }
}

private struct AssistantBubble: View {
    let text: String
    /// nil while the reply is still streaming: no reply actions then.
    var onReadAloud: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).textSelection(.enabled)
            if let onReadAloud { ReplyActionsView(text: text, onReadAloud: onReadAloud) }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
