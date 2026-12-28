import PocketAgentCore
import SwiftUI

/// The lock screen, and before it the one-time question whether to lock at all. Shows no content.
struct AppLockView: View {
    let lock: AppLockController
    /// A meeting goes on recording behind the lock; the screen says so (never what was said).
    let meeting: MeetingSession?

    private var isRecording: Bool { meeting?.state == .recording }

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "lock.fill")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if lock.phase == .choosing { choice } else { locked }
            if let message = lock.message {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var locked: some View {
        Text("ロック中").font(.title2.bold())
        if isRecording {
            Label("会議を録音中", systemImage: "record.circle").foregroundStyle(.red)
        }
        Button("ロックを解除") { Task { await lock.unlock() } }
            .buttonStyle(.borderedProminent)
            .disabled(lock.phase == .authenticating)
    }

    @ViewBuilder
    private var choice: some View {
        Text("アプリをロックしますか？").font(.title2.bold())
        Text("アプリを開くたびに Face ID などで本人か確かめてから、会話や記録を表示します。Face ID が使えないときは、iPhone のパスコードで開けます。")
        Button {
            Task { await lock.answerFirstChoice(lockOn: true) }
        } label: {
            Text("ロックする").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(lock.isChanging)
        Button("ロックせずに使う") { Task { await lock.answerFirstChoice(lockOn: false) } }
            .disabled(lock.isChanging)
        Text("\(SettingsRow.vault.place)でいつでも変えられます。").font(.footnote).foregroundStyle(.secondary)
    }
}

/// The lock's place in Settings, kept as one section so it can move as a whole.
struct AppLockSettingsSection: View {
    @Environment(AppLockController.self) private var lock

    var body: some View {
        Section {
            // Moves only after the authentication; `isChanging` puts a refused switch back.
            Toggle("アプリをロック", isOn: Binding(
                get: { lock.isEnabled },
                set: { enabled in Task { await lock.setEnabled(enabled) } }))
                .disabled(lock.isChanging)
            if let message = lock.message {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("ロック")
        } footer: {
            Text("アプリを開くときと戻ったときに、Face ID などか iPhone のパスコードで確かめます。ロックすると、音声入力と回答の生成は止まります。会議の録音は続きます。")
        }
    }
}
