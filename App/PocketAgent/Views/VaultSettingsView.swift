import PocketAgentCore
import SwiftData
import SwiftUI

/// 設定 → 金庫: the lock on what is stored here, and the way to erase all of it.
struct VaultSettingsView: View {
    let credentials: any CredentialStore
    let tokenStore: any CredentialStore
    let journal: any JournalStore
    let measurementLog: MeasurementLog
    let developer: DeveloperSettings

    @Environment(\.modelContext) private var modelContext
    @Environment(JournalDraftStore.self) private var drafts
    @State private var confirmErase = false
    @State private var eraseStatus: String?
    @State private var erasing = false

    var body: some View {
        Form {
            AppLockSettingsSection()

            Section("データ") {
                Button("全データ削除", role: .destructive) { confirmErase = true }
                if let eraseStatus {
                    Text(eraseStatus).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(SettingsRow.vault.title)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(erasing)
        .confirmationDialog(
            "会話・日誌・下書き・測定ログ・APIキー・GitHub トークンをすべて削除します", isPresented: $confirmErase, titleVisibility: .visible
        ) {
            Button("全データ削除", role: .destructive) { Task { await eraseAll() } }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private func eraseAll() async {
        guard !erasing else { return }
        erasing = true
        defer { erasing = false }
        do {
            try await DataReset.eraseAll(
                context: modelContext,
                journal: journal,
                credentials: credentials, githubToken: tokenStore,
                measurementLog: measurementLog, drafts: drafts)
            developer.isEnabled = false
            eraseStatus = "すべてのデータを削除しました"
        } catch {
            eraseStatus = "削除を完了できませんでした。もう一度お試しください"
        }
    }
}
