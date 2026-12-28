import PocketAgentCore
import SwiftUI

/// Makes a saved record editable around its detail screen. After an edit the corrected words are
/// offered for the dictionary in a bar at the bottom, so a long transcript needs no scrolling to reach them.
struct EditableRecordView<Content: View>: View {
    private let journal: any JournalStore
    private let content: (JournalEntry) -> Content
    private let userTerms = UserTermStore.shared

    @State private var entry: JournalEntry
    @State private var isEditing = false
    @State private var suggestions: [UserTerm] = []
    @State private var termError: String?

    init(
        entry: JournalEntry, journal: any JournalStore,
        @ViewBuilder content: @escaping (JournalEntry) -> Content
    ) {
        self.journal = journal
        self.content = content
        _entry = State(initialValue: entry)
    }

    var body: some View {
        content(entry)
            .safeAreaInset(edge: .bottom) {
                if let editedAt = entry.editedAt { editBar(editedAt) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("編集") { isEditing = true }
                }
            }
            .sheet(isPresented: $isEditing) {
                RecordEditSheet(entry: entry, journal: journal) { finishEdit($0) }
            }
    }

    private func editBar(_ editedAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(suggestions) { term in
                HStack {
                    Text("\(term.misrecognition) → \(term.correction)")
                    Spacer()
                    if userTerms.terms.contains(term) {
                        Label("覚えました", systemImage: "checkmark").foregroundStyle(.secondary)
                    } else {
                        Button("辞書に覚える") { remember(term) }.buttonStyle(.bordered)
                    }
                }
                .font(.footnote)
            }
            if let termError {
                Text(termError).font(.footnote).foregroundStyle(.red)
            }
            Text("編集済み \(editedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.bar)
    }

    private func finishEdit(_ updated: JournalEntry) {
        // Only speech is misrecognized; a typed record teaches nothing.
        let found = updated.source == .voice ? UserTermSuggester.suggestions(before: entry, after: updated) : []
        suggestions = found.filter { !userTerms.terms.contains($0) }
        termError = nil
        entry = updated
    }

    private func remember(_ term: UserTerm) {
        do {
            try userTerms.remember(term)
            termError = nil
        } catch {
            termError = UserTermStore.writeFailedText
        }
    }
}

/// The title and one text at a time (本文 or 原文), filling one screen; only the text itself scrolls.
private struct RecordEditSheet: View {
    enum Part: Hashable {
        case body, transcript
    }

    let entry: JournalEntry
    let journal: any JournalStore
    let onSaved: (JournalEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var text: String
    @State private var transcript: String
    @State private var part = Part.body
    @State private var isSaving = false
    @State private var message: String?
    @State private var confirmDiscard = false

    init(entry: JournalEntry, journal: any JournalStore, onSaved: @escaping (JournalEntry) -> Void) {
        self.entry = entry
        self.journal = journal
        self.onSaved = onSaved
        _title = State(initialValue: entry.title ?? "")
        _text = State(initialValue: entry.body)
        _transcript = State(initialValue: entry.transcript ?? "")
    }

    private var edit: JournalEdit { JournalEdit(body: text, transcript: transcript, title: title) }
    private var hasChanges: Bool { edit.changes(entry) }
    private var hasTranscript: Bool { entry.transcript?.isEmpty == false }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextField("見出し", text: $title)
                    .textFieldStyle(.roundedBorder)
                if hasTranscript {
                    Picker("編集する文章", selection: $part) {
                        Text("本文").tag(Part.body)
                        Text("原文").tag(Part.transcript)
                    }
                    .pickerStyle(.segmented)
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                // Two editors, not one with a switching binding: each text keeps its own undo history.
                switch part {
                case .body: TextEditor(text: $text).accessibilityLabel("本文")
                case .transcript: TextEditor(text: $transcript).accessibilityLabel("原文")
                }
            }
            .padding()
            .disabled(isSaving)
            .navigationTitle("記録を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        if hasChanges { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving || !hasChanges || !edit.isSavable)
                }
            }
            .confirmationDialog("変更を破棄しますか？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("破棄", role: .destructive) { dismiss() }
                Button("戻る", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(isSaving || hasChanges)
    }

    private func save() {
        let changed = edit
        isSaving = true
        message = nil
        Task {
            defer { isSaving = false }
            do {
                guard let updated = try await journal.edit(id: entry.id, changed) else {
                    message = "この記録は削除されています。"
                    return
                }
                onSaved(updated)
                dismiss()
            } catch {
                message = "変更を保存できませんでした。もう一度お試しください。"
            }
        }
    }
}

/// The words the user taught, with delete. Words are added from an edited record only.
struct UserTermsView: View {
    private let userTerms = UserTermStore.shared
    @State private var message: String?
    @State private var confirmClear = false

    var body: some View {
        List {
            if userTerms.loadFailed {
                Section {
                    Text(UserTermStore.loadFailedText).foregroundStyle(.red)
                    Button("辞書を空にする", role: .destructive) { confirmClear = true }
                }
            }
            if let message {
                Text(message).foregroundStyle(.red)
            }
            Section {
                if userTerms.terms.isEmpty, !userTerms.loadFailed {
                    Text("まだありません。音声の記録を編集して言葉を直すと、ここに追加できます。")
                        .foregroundStyle(.secondary)
                }
                ForEach(userTerms.terms) { term in
                    Text("\(term.misrecognition) → \(term.correction)")
                }
                .onDelete { offsets in forget(offsets.map { userTerms.terms[$0] }) }
            } footer: {
                Text("文字起こしに左の言葉が出たら、右の言葉に置き換えます。左にスワイプすると削除できます。")
            }
        }
        .navigationTitle("辞書")
        .navigationBarTitleDisplayMode(.inline)
        .task { _ = userTerms.currentTerms() }
        .confirmationDialog("辞書の言葉をすべて消しますか？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("すべて消す", role: .destructive) { clear() }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private func forget(_ terms: [UserTerm]) {
        do {
            for term in terms { try userTerms.forget(term) }
            message = nil
        } catch {
            message = UserTermStore.writeFailedText
        }
    }

    private func clear() {
        do {
            try userTerms.clear()
            message = nil
        } catch {
            message = UserTermStore.writeFailedText
        }
    }
}
