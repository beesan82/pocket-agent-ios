import PocketAgentCore
import SwiftUI

/// Record home: short notes and meetings, with one list of saved records.
struct JournalView: View {
    @Environment(JournalDraftStore.self) private var drafts
    let journal: any JournalStore
    let meeting: MeetingSession
    let settings: ModelSettings
    let availability: any ModelAvailabilityChecking
    let mlxStore: MLXModelStore
    let mlxRuntime: MLXRuntime
    let measurementLog: MeasurementLog
    let settingsView: SettingsView

    @State private var entries: [JournalEntry] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var confirmDiscardDraft = false
    @State private var resumingDraft = false
    @State private var listError: String?
    /// Kept apart from `listError` so the reload after a failed delete does not hide it.
    @State private var deleteError: String?
    @State private var speech = SpeechCapture()
    @State private var speechMessage: String?
    @State private var setup = RecordingSetup()
    @State private var confirmSetup = false
    @State private var capture: CaptureRequest?
    /// A recording ended by the app lock: opened after unlocking, kept as the draft until then.
    @State private var heldCapture: CaptureRequest?
    @Environment(AppLockController.self) private var lock
    @State private var reloadToken = 0
    @FocusState private var inputFocused: Bool

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var meetingIsOpen: Bool {
        switch meeting.state {
        case .preparing, .recording, .paused, .finishing: true
        case .idle, .saved, .failed: false
        }
    }

    private var meetingNeedsSaveRetry: Bool {
        meeting.state == .failed(MeetingSession.saveFailedText)
    }

    private var meetingStatus: String? {
        switch meeting.state {
        case .preparing: "会議を準備中"
        case .recording: "会議を録音中"
        case .paused: "会議の録音が中断中"
        case .finishing: "会議を保存中"
        case let .failed(message) where message == MeetingSession.saveFailedText: "会議の保存に失敗"
        case .idle, .saved, .failed: nil
        }
    }

    private enum MeetingRoute: Hashable {
        case start, prepare
    }

    var body: some View {
        List {
            Section {
                NavigationLink(value: meetingIsOpen || meetingNeedsSaveRetry ? MeetingRoute.prepare : .start) {
                    Label(
                        meetingNeedsSaveRetry ? "会議の保存を再試行" : meetingIsOpen ? "会議に戻る" : "会議を開始",
                        systemImage: "waveform")
                }
                .disabled(isRecordingBusy)
                if !meetingIsOpen && !meetingNeedsSaveRetry {
                    NavigationLink("会議の準備・言語", value: MeetingRoute.prepare)
                    .disabled(isRecordingBusy)
                }
            } header: {
                if let meetingStatus { Text(meetingStatus) }
            }
            if let draft = drafts.draft {
                Section("保存前の下書き") {
                    Text(String(draft.transcript.prefix(80))).lineLimit(3)
                    Button("下書きを再開") { resumeDraft(draft) }.disabled(isRecordingBusy)
                    Button("下書きを破棄", role: .destructive) { confirmDiscardDraft = true }
                        .disabled(isRecordingBusy)
                }
            }
            if let message = drafts.errorMessage {
                Section {
                    Text(message).foregroundStyle(.red)
                    Button("下書きを破棄", role: .destructive) { confirmDiscardDraft = true }
                }
            }
            if let listError {
                Text(listError).foregroundStyle(.red)
            }
            if let deleteError {
                Text(deleteError).foregroundStyle(.red)
            }
            if loaded, visibleEntries.isEmpty, listError == nil {
                Text(isSearching ? "見つかりませんでした。" : "日誌はまだありません。下の録音ボタンかテキスト欄から記録しましょう。")
                    .foregroundStyle(.secondary)
            }
            ForEach(sections, id: \.day) { section in
                Section(section.day.formatted(.dateTime.year().month().day().weekday())) {
                    ForEach(section.entries) { entry in
                        NavigationLink {
                            EditableRecordView(entry: entry, journal: journal) { entry in
                                JournalEntryDetailView(entry: entry, settings: settings)
                            }
                        } label: {
                            JournalRow(entry: entry)
                        }
                        // A push would end the recording (onDisappear).
                        .disabled(isRecordingBusy)
                    }
                    .onDelete { offsets in delete(offsets.map { section.entries[$0].id }) }
                }
            }
        }
        .navigationTitle("記録")
        .navigationDestination(for: MeetingRoute.self) { route in
            meetingView(autoStart: route == .start)
        }
        .searchable(text: $query, prompt: "記録を検索")
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完了") { inputFocused = false }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    settingsView
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("設定")
                .disabled(isRecordingBusy)
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    UserTermsView()
                } label: {
                    Image(systemName: "character.book.closed")
                }
                .accessibilityLabel("辞書")
                .disabled(isRecordingBusy)
            }
        }
        .safeAreaInset(edge: .bottom) { recorder }
        .task(id: TaskKey(query: query, token: reloadToken)) { await reload() }
        .onAppear {
            if loaded { reloadToken += 1 }
        }
        .onChange(of: meeting.state) { _, state in
            if state == .saved { reloadToken += 1 }
        }
        .task { await speech.refreshAvailability() }
        .sheet(item: $capture, onDismiss: { drafts.pauseComposer() }) { request in
            JournalCaptureView(
                request: request, journal: journal, settings: settings, availability: availability,
                mlxStore: mlxStore, mlxRuntime: mlxRuntime, measurementLog: measurementLog
            ) {
                reloadToken += 1
            }
        }
        .recordingSetupDialog(isPresented: $confirmSetup, languages: "日本語") { beginSetup() }
        .endsRecordingSetup(setup)
        .onDisappear { stopRecordingOnLeave() }
        .onChange(of: lock.isLocked) { _, locked in
            if locked {
                stopRecordingOnLeave()
            } else if let held = heldCapture {
                heldCapture = nil
                capture = held
            }
        }
        .confirmationDialog("下書きを破棄しますか？", isPresented: $confirmDiscardDraft, titleVisibility: .visible) {
            Button("破棄", role: .destructive) {
                do { try drafts.clear() }
                catch { /* The draft error is shown above. */ }
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private func meetingView(autoStart: Bool) -> MeetingView {
        MeetingView(
            autoStart: autoStart, meeting: meeting, settings: settings, availability: availability,
            mlxStore: mlxStore, mlxRuntime: mlxRuntime, measurementLog: measurementLog,
            settingsView: settingsView)
    }

    private var hasOtherDraft: Bool {
        drafts.hasOtherDraft || resumingDraft
    }

    private func resumeDraft(_ draft: JournalDraft) {
        guard !resumingDraft, drafts.draft?.id == draft.id else { return }
        resumingDraft = true
        Task {
            defer { resumingDraft = false }
            do {
                if let current = try await drafts.resumeDraft(lookup: { try await journal.entry(id: $0) }) {
                    capture = CaptureRequest(source: current.source, transcript: current.transcript,
                        draft: current, resumesDraft: true)
                } else {
                    reloadToken += 1
                }
            } catch { listError = "下書きを開けませんでした。もう一度お試しください。" }
        }
    }

    // MARK: List

    private struct TaskKey: Equatable {
        let query: String
        let token: Int
    }

    private struct DaySection {
        let day: Date
        let entries: [JournalEntry]
    }

    /// Without the entry a running or not yet saved meeting is still writing: the row at the top stands for it.
    private var visibleEntries: [JournalEntry] {
        guard let unfinished = meeting.unfinishedEntryID else { return entries }
        return entries.filter { $0.id != unfinished }
    }

    /// Entries arrive newest first; grouping keeps that order in each day.
    private var sections: [DaySection] {
        let calendar = Calendar.current
        var result: [DaySection] = []
        for entry in visibleEntries {
            let day = calendar.startOfDay(for: entry.createdAt)
            if let last = result.last, last.day == day {
                result[result.count - 1] = DaySection(day: day, entries: last.entries + [entry])
            } else {
                result.append(DaySection(day: day, entries: [entry]))
            }
        }
        return result
    }

    private func reload() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            // Debounce typing; a newer key cancels this task.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        do {
            let found = trimmed.isEmpty ? try await journal.all() : try await journal.search(trimmed)
            guard !Task.isCancelled else { return }
            entries = found
            listError = nil
        } catch {
            guard !Task.isCancelled else { return }
            listError = "日誌を読み込めませんでした。"
        }
        loaded = true
    }

    private func delete(_ ids: [UUID]) {
        let journal = journal
        Task {
            do {
                for id in ids { _ = try await journal.delete(id: id) }
                deleteError = nil
            } catch {
                deleteError = "日誌を削除できませんでした。"
            }
            // Reload either way: a partial delete must show what is really left.
            reloadToken += 1
        }
    }

    // MARK: Recording

    private var isRecordingBusy: Bool {
        switch speech.state {
        case .preparing, .recording, .finishing: true
        case .idle, .failed: false
        }
    }

    private var recorder: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isRecordingBusy {
                RecordingSetupPanel(setup: setup, reason: speech.reason, isBlocked: isRecordingBlocked) { beginSetup() }
            }
            if case let .failed(text) = speech.state {
                Text(text).font(.footnote).foregroundStyle(.red)
            }
            if let speechMessage {
                Text(speechMessage).font(.footnote).foregroundStyle(.red)
            }
            if isRecordingBusy {
                // Final text dark, the tentative tail light.
                Text("\(speech.finalText)\(Text(speech.volatileText).foregroundStyle(.secondary))")
                    .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                recordButton
                TextField("テキストで記録", text: Binding(get: { drafts.composerText },
                    set: { drafts.editComposer($0) }), axis: .vertical)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isRecordingBusy || hasOtherDraft)
                Button("記録") { recordText() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRecordingBusy || hasOtherDraft || drafts.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .background(.bar)
    }

    @ViewBuilder
    private var recordButton: some View {
        switch speech.state {
        case .recording:
            Button { stopRecording() } label: {
                Image(systemName: "stop.circle.fill").font(.title)
            }
            .tint(.red)
            .accessibilityLabel("録音を停止")
        case .preparing, .finishing:
            ProgressView().frame(width: 34, height: 34)
                .accessibilityLabel("音声入力を準備中")
        case .idle, .failed:
            Button { micTapped() } label: {
                Image(systemName: "mic.circle.fill").font(.title)
            }
            .disabled(isRecordingBlocked || setup.isBusy || speech.reason?.canBePrepared == false)
            .accessibilityLabel("録音")
            .accessibilityHint(meetingIsOpen ? "会議中は短い音声入力を開始できません" : speech.reason?.userMessage ?? "")
        }
    }

    private func recordText() {
        inputFocused = false
        let text = drafts.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        capture = CaptureRequest(source: .text, transcript: text, draft: drafts.draft)
    }

    /// A draft or a meeting in progress; also checked again after the setup, which can take minutes.
    private var isRecordingBlocked: Bool {
        drafts.draft != nil || drafts.errorMessage != nil || meetingIsOpen
    }

    private func micTapped() {
        guard let reason = speech.reason else { return startRecording() }
        if reason.needsDownload { confirmSetup = true } else { beginSetup() }
    }

    private func beginSetup() {
        inputFocused = false
        setup.begin(with: speech) { startRecording() }
    }

    private func startRecording() {
        guard !isRecordingBlocked, !isRecordingBusy else { return }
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

    private func stopRecording() {
        let wasRecording = speech.state == .recording
        Task {
            await speech.stop()
            openCaptureFromSpeech(wasRecording: wasRecording)
        }
    }

    /// Leaving the tab, or locking the app, ends the recording; what was recognized still opens for saving.
    private func stopRecordingOnLeave() {
        guard isRecordingBusy else { return }
        let wasRecording = speech.state == .recording
        Task {
            await speech.stop()
            openCaptureFromSpeech(wasRecording: wasRecording)
        }
    }

    /// Stopped during preparation (nothing recorded): just back to idle, no message.
    private func openCaptureFromSpeech(wasRecording: Bool) {
        guard wasRecording else { return }
        guard case .idle = speech.state else { return }  // a failure is shown by `speech.state`
        let text = speech.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            speechMessage = "音声を認識できませんでした。もう一度お試しください。"
            return
        }
        guard lock.isLocked else {
            capture = CaptureRequest(source: .voice, transcript: text)
            return
        }
        // Not opened behind the lock: the sheet would load a model and summarize there. Written down
        // at once, because the app may be ended before it is unlocked. Recording needs an empty draft
        // slot, so nothing is overwritten.
        let draft = JournalDraft(source: .voice, transcript: text)
        do { try drafts.save(draft) } catch { /* Shown by the store; the text stays in memory. */ }
        heldCapture = CaptureRequest(source: .voice, transcript: text, draft: draft)
    }
}

private struct JournalRow: View {
    let entry: JournalEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.source == .voice ? "mic" : "text.alignleft")
                .foregroundStyle(.secondary)
                .accessibilityLabel(entry.source == .voice ? "音声" : "テキスト")
            VStack(alignment: .leading, spacing: 4) {
                if let title = entry.title, !title.isEmpty {
                    Text(title).font(.headline).lineLimit(1)
                }
                Text(entry.body).lineLimit(2)
                Text(entry.createdAt.formatted(date: .omitted, time: .shortened)
                    + (entry.editedAt == nil ? "" : "・編集済み"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// One entry in full, with the original text when the body is a summary.
struct JournalEntryDetailView: View {
    let entry: JournalEntry
    let settings: ModelSettings

    @State private var readAloud = ReadAloudController.shared
    @State private var voiceModel = ChibiModelStore.shared

    /// The body is a summary only when the original text was kept next to it.
    private var isSummary: Bool { entry.transcript?.isEmpty == false }

    var body: some View {
        List {
            Section {
                Text(entry.body).textSelection(.enabled)
                if isSummary {
                    // Only on a tap: a summary is never read by itself (ADR-067).
                    if readAloud.state != .speaking, voiceModel.readyDirectory != nil {
                        Button("要約を読み上げる", systemImage: "speaker.wave.2") {
                            readAloud.speak(text: entry.body, voice: settings.readAloudVoice)
                        }
                    }
                    if readAloud.state != .idle || voiceModel.readyDirectory == nil {
                        ReadAloudStatusView(
                            needsModel: true, settings: settings)
                    }
                }
            } header: {
                Text(entry.createdAt.formatted(date: .long, time: .shortened))
            }
            if let transcript = entry.transcript, !transcript.isEmpty {
                Section("原文") {
                    Text(transcript).textSelection(.enabled)
                }
            }
            Section {
                Label(
                    entry.source == .voice ? "音声で記録" : "テキストで記録",
                    systemImage: entry.source == .voice ? "mic" : "text.alignleft")
                if entry.origin == .noteTool {
                    Text("チャットのメモ機能で保存").foregroundStyle(.secondary)
                }
                if entry.isUnfinishedMeeting {
                    Text("終了していない会議なので、チャットの回答には使いません。使うには、見出しの「（途中まで）」を消してください。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(entry.title ?? "記録")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { readAloud.stop() }
    }
}
