# Decisions (ADR)

各項目: 決定 / 理由 / 影響要件 / 状態。

## ADR-001 プロジェクト生成に XcodeGen を採用
- 決定: `project.yml` から CI 上で `.xcodeproj` を生成し、`.xcodeproj` はコミットしない。
- 理由: Windows で pbxproj を手編集するのは事実上不可能。YAML なら差分レビューも容易（要件3.1「プロジェクト生成」）。
- リスク: CI の `brew install xcodegen` はバージョン非固定。問題が出たら mint 等でピン留めする。
- 状態: 採用（CI 未実行）
  - 注記（2026-11-17、ADR-053）: 「CI 未実行」は起票時点の記述。現在は CI が稼働しており、XcodeGen によるプロジェクト生成は毎回の実行に含まれる（`AGENTS.md` の CI の流れ。記録上の直近の全ステップ成功は ADR-051 の run 42922352418）。

## ADR-002 AgentRunKit を exact 6.1.0 に固定
- 決定: `exactVersion: 6.1.0`。tag `v6.1.0` の commit は `a7ac823ca42d4ecff386a83c10a44a97bd391cdb`（2026-10-18 GitHub API で確認）。
- 理由: 要件13章「API変更／不安定さ」対策。`from:` では意図しない更新が入る。
- 状態: 採用・確定。`Packages/PocketAgentRuntime/Package.resolved`（CI run 39101123691 の生成物、推移依存含む 10 件）をコミット。CI は生成した Xcode プロジェクトに同じファイルを置いてから解決し、ピンがずれたら失敗する（run 39101910024 で `pins match (10 packages)`）。 → pin ファイルの場所は ADR-036 で `App/Package.resolved` に変更

## ADR-003 ドメインを AgentRunKit 非依存の Swift Package に分離
- 決定: `Packages/PocketAgentCore` は Foundation のみに依存。AgentRunKit 呼び出しは `App/PocketAgent/Adapters` に限定。
- 理由: 要件3.3 設計原則、14章-3。SDK 交換時（代替案「薄い独自 Runtime」）の影響範囲を限定。
- 状態: 採用

## ADR-004 LINE 共有 URL は RFC 3986 unreserved 以外をすべて percent-encode
- 決定: `https://line.me/R/share?text=` の値を `A-Z a-z 0-9 - . _ ~` 以外すべてエンコードし、`URLComponents.percentEncodedQueryItems` に設定する。
- 理由: `URLComponents.queryItems` は `+` などをエンコードしないため、受信側で空白に化ける可能性がある（要件9.1、AT-06）。
- 状態: 実装済み・ユニットテストあり（CI 未実行）
  - 注記（2026-11-17、ADR-053）: 「CI 未実行」は起票時点の記述。現在は CI が稼働しており、Core の `LineShareURLBuilderTests` は毎回のパッケージテストで実行される。実機での画面遷移は未検証のまま（ADR-016）。

## ADR-005 最低 OS は iOS 26.0
- 決定: deployment target iOS 26.0（要件3.2）。AgentRunKit 自体は iOS 18+ だが FoundationModelsClient は iOS 26+。
- 状態: 採用

## ADR-006 CI runner は `macos-26`、Xcode は 26.x の最新を選択
- 決定: runner image に同梱の `/Applications/Xcode_26*.app` から最新を `xcode-select` する。
- 理由: AgentRunKit v6.1.0 は Xcode 26+ 必須。runner の Xcode 構成は変わるため、ログに実際の版を出力して証跡にする。
- 状態: 採用（未実行。Xcode 26 が見つからなければ CI が明示的に失敗する）
  - 注記（2026-11-17、ADR-053）: 「未実行」は起票時点の記述。CI は稼働中で、ランナーと Xcode の決定そのものは ADR-030 で置き換えられた（現行は `xcode-27` ランナー、Xcode 27.0 固定）。

## ADR-007 FakeLLM は自前の `ScriptedLLMClient`、安全ルールは `AgentRunner` に集約
- 決定: `AgentRunKitTesting.TestLLMClient` は使わず、`LLMClient` に準拠した台本再生型の FakeLLM をテスト側に置く。AgentRunKit の `Agent` は `Packages/PocketAgentRuntime` の `AgentRunner` で包む。
- 理由（v6.1.0 ソースで確認）:
  - `TestLLMClient` は渡されたツールを毎回全部呼ぶ作りで、「拒否後に終了」「同じツールを2回」などの台本を組めない。
  - `approvalPolicy != .none` で `approvalHandler` が nil だと precondition でクラッシュする → `AgentRunner` は常にハンドラを渡す。
  - `.approveAlways` はセッション中そのツールの承認を省略する → 外部副作用（LINE 共有）では `.approve` に格下げし、毎回確認する（要件7章「重複共有を抑止」）。
  - 反復上限は例外ではなく `FinishReason.maxIterationsReached` で返る。キャンセルは `CancellationError` として投げられる → `AgentRunOutcome.cancelled` に変換。
  - 終了は予約ツール `finish`（引数 `{"content": String, "reason": String?}`）。テキストのみの応答では終了しない（`ContentOnlyTerminatingClient` は package 内部のみ）。
- 影響要件: FR-04, FR-05, FR-06, AT-05, AT-08, AT-09
- 状態: 実装済み（CI 未実行）
  - 注記（2026-11-17、ADR-053）: 「CI 未実行」は起票時点の記述。現在は CI が稼働しており、Runtime の `AgentRunnerTests` ほかは毎回のパッケージテストで実行される。

## ADR-008 SDK のクライアントは包まずに `AgentRunner` へ渡す
- 決定: `ClaudeAdapter.makeClient` は `AnthropicClient` をそのまま返し、Apple は `FoundationModelsClient<EmptyContext>` をそのまま使う。選択の判断は Core の `ModelBackendResolver<Backend>`（AgentRunKit 非依存のジェネリック）に置く。
- 理由（v6.1.0 ソースで確認）: `Agent` はテキストのみの応答で終了するかを `client is any ContentOnlyTerminatingClient`（package 可視）で判定する。`AnthropicClient` と `FoundationModelsClient` は準拠済みだが、独自ラッパーは準拠できず、テキスト応答でも終了せず反復上限まで回る。
- 検証: `ClaudeAdapterTests.textReplyCompletesRunInOneRoundTrip`（URLProtocol スタブで実 `AnthropicClient` → `AgentRunner` が 1 回の HTTP で `.completed`）— CI run 39101123691 で合格。
- 影響要件: FR-01, FR-02, AT-01, AT-04
- 状態: 採用

## ADR-009 Apple ローカルには当面ツールを渡さない
- 決定: `FoundationModelsClient(tools:context:instructions:)` の `tools` は空で生成する。
- 理由（v6.1.0 ソースで確認）: `FoundationModelsClient` は渡されたツールを `FMToolAdapter` 経由で FoundationModels のセッション内から直接 `execute` する。`Agent` の `approvalPolicy` / 承認ハンドラを通らないため、外部副作用ツール（LINE 共有）を渡すと承認なしで実行され得る（FR-05 違反）。
- 対策（実装済み）: `ToolApprovalGate.wrap(_:approval:)`（Runtime）が各ツールを `ApprovalGatedTool` で包み、`execute` の前で `AgentRunner` と同じ規則を適用する（読み取り専用以外は確認、外部副作用はセッション承認を格下げ、確認中のキャンセルは `CancellationError` でツール未実行）。セッション承認は `wrap` 呼び出し単位（会話単位）。
- Apple ローカルにツールを渡すときは必ず `ToolApprovalGate.wrap` の戻り値を使う。チャットは Apple ローカルのクライアントへ、`ToolApprovalGate.wrap` で包んだ 5 つのメモツール（save_note / edit_note / list_notes / search_notes / delete_note）を渡している。承認シートで拒否された呼び出しも「試行」として記録される（ADR-028）。
- 検証: `ApprovalGatedToolTests` 8 件（CI run 39101910024）。FoundationModels セッション内からの実呼び出しは第1段階の TestFlight で確認予定（docs/verification/2026-10-19-apple-local-tools.md）。
- 影響要件: FR-05, AT-05, AT-08
- 状態: 採用 → 置き換え: ADR-037（端末内は FM セッション内のツールを `Tool.call` の中で承認）

## ADR-010 APIキーは Keychain generic password（ThisDeviceOnly）
- 決定: `KeychainCredentialStore`（service `com.beesan82.pocketagent.anthropic`（2026-10-18 に Bundle ID 確定に合わせて変更。実機インストール前なので移行不要） / account `api-key`、`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`）。保存は Update→なければ Add。エラーは `OSStatus` だけを持つ `KeychainError`。
- 理由: 要件 NFR「Keychain」。バックアップ・iCloud 同期に乗せない。エラー文言からキーが漏れない。
- 画面はキーを再表示しない（「保存済み」のみ）。モデル選択・モデル ID は秘密ではないので UserDefaults（`pocketagent.modelChoice` / `pocketagent.claudeModel`）。
- エラー表示は `LLMErrorDescriber` 経由のみ。AgentRunKit の `httpError` はレスポンス本文を含むため、`error` をそのまま画面やログに出さない。
- 影響要件: AT-01, AT-11
- 状態: 採用

## ADR-011 Claude の既定モデル ID は `claude-sonnet-5-5`
- 決定: 既定 `claude-sonnet-5-5`、`maxTokens` 1024。設定画面で変更可。
- 理由: 1往復検証の費用と速度のバランス（筆者の判断。ユーザー未確認）。
- 状態: 暫定（凍結）
  - 注記（2026-11-17、ADR-053）: 所有者は Claude 経路を使っていない（ADR-042「クラウドは使えない」）。所有者が Claude 経路を使わない間は、この決定を暫定のまま凍結し、製品化の形が決まるまで既定モデル ID と `maxTokens` に触らない。実 API での 1 往復は実機未検証のまま（`docs/phase0-checklist.md` の 0-5）。

## ADR-012 CI の単体テストはシミュレータ向けアドホック署名で実行
- 決定: `xcodebuild test` のみ `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`（Sign to Run Locally）。`xcodebuild build` は無署名のまま。
- 理由: 無署名（`CODE_SIGNING_ALLOWED=NO`）では Keychain が `errSecMissingEntitlement`(-34018) を返した（run 39100885741）。アドホック署名で合格（run 39101123691）。証明書・Team ID・シークレットは不要。
- 状態: 採用

## ADR-013 「この会話では許可」は ChatSession の寿命で有効（Runtime の `ConversationApprovals`）
- 決定: 会話単位の許可ストア `ConversationApprovals`（actor）でユーザーの `ApprovalHandler` を包み、`AgentRunner` と `ToolApprovalGate` の両経路に同じハンドラとして渡す。許可済みツールはダイアログなしで `.approveOnce` を返す。`delete_note`（`appInternalDelete`）と外部副作用ツールは許可を受け付けず毎回確認する。
- 理由: AgentRunKit 6.1.0 の `.approveAlways` は `run` 1 回ごとにリセットされる（`AgentLoopState.sessionAllowlist`、ソース確認済み）ため SDK には頼れない。
- 範囲の縮小（最終レビュー I3 への裁定）: 当初設計は「会話全体（再オープン・モデル切替をまたぐ）」だったが、実装は `ChatSession` が生きている間（チャット画面を開いている間）に限る。画面を離れると許可はリセットされ、再び聞かれる。モデル切替をまたぐ保持は `sessionApprovalSurvivesModelSwitch` で確認（チャット画面を開いたままの切替）。会話を開き直すたびの再確認が煩わしければ実機で見直す。
- 安全側: 範囲が狭いほど確認が増えるだけで、承認なしの副作用は増えない。ナビゲーション横断のレジストリを避けられる。
- 影響要件: FR-05, AT-05, AT-08
- 状態: 採用（Unit 合格・CI run 39114462235。実機未検証）

## ADR-014 メモツールは `ToolResult.error` を返し throw しない
- 決定: `save_note` / `list_notes` / `search_notes` / `delete_note` は、引数不正・ストア失敗・未知の id のいずれも `ToolResult.error` で返し、例外を投げない。
- 理由（v6.1.0 ソースで確認）: `FMToolAdapter` は `execute` の例外を再 throw し、FoundationModels のセッション全体が止まる。エラーはモデルへの結果として返すほうが会話を続けられる。
- 検証: `NoteToolsTests.invalidArgumentsNeverTouchStore` / `unknownIdIsReportedNotThrown` / `storeErrorsBecomeToolErrors`（CI run 39109697611、最終 39114462235）。
- 影響要件: FR-04, AT-05
- 状態: 採用

## ADR-015 逐次（ストリーミング）表示を後回し（FR-01 からの意図的な逸脱）
- 決定: Phase 1（プレーン版）では返答をまとめて表示する。
- 理由: 最小の土台で使い方を探すことを優先（設計「非ゴール」）。生成中は進行表示と停止ボタンのみ。
- 影響要件: FR-01（Must のため未達として扱う。次版で実装）
- 状態: 暫定（次版で解消）

## ADR-016 LINE 共有は画面のボタンのみ（ツールにしない）、AT-07 に「送信済み」状態は存在しない
- 決定: 共有は各アシスタント返答の「LINEで共有」ボタン → 確認ダイアログ → `LineShareURLBuilder` の URL を `openURL`。エージェントが共有を起動するツールは作らない。Core の `ShareFlow` に「送信済み」にあたる状態は持たず、表示は「LINEの共有画面を開きました（送信は未確認）」まで。
- 理由: 共有先選択画面を開くことと送信完了は別（CLAUDE.md）。貼り付け文に含まれる指示で共有が起動しない（要件9.1）。
- 検証: `ShareFlowTests.openedMessageNeverClaimsSent` / `confirmOnlyWhileConfirming` / `failedOpenIsReported` ほか（CI run 39108753238、最終 39114462235）。実機の画面遷移は未検証。
- 影響要件: FR-07, FR-08, US-01, AT-06, AT-07
- 状態: 採用

## ADR-017 Apple 端末内モデルは AgentRunKit 6.1.0 ではシングルターン。履歴は 1 つのプロンプトへ畳む
- 決定: Apple 経路は `ConversationContext.appleLocalPrompt(history:message:budget:)` で履歴を「これまでの会話: … / 今回のメッセージ: …」として 1 つの user メッセージに畳み、`history: []` で `run` する。システムプロンプトは唯一の `.system` メッセージとして渡し、貼り付けテキストは instructions に入れない（信頼できない入力）。Claude 経路は従来どおり構造化 history。
- 理由（v6.1.0 `FMMessageMapper.swift` で確認）: 先頭の `.system` と非空の `.user` ちょうど 1 件のみ許可され、`.assistant` / `.tool` は `featureUnsupported`。畳まないと 2 ターン目から失敗する。
- 経緯: 最終レビュー（C1）で発見。テストの fake（`FakeLLMClient.foundationModelsContract`）が mapper の制約を再現するようになった。
- 検証: `ConversationContextTests.appleLocalPrompt*`、`ChatSessionTests.appleLocalSecondTurnSendsOneFoldedPrompt`（CI run 39114462235）。実際の Foundation Models に対する複数ターンは実機未検証。
- 影響要件: FR-02, US-03, AT-02, AT-14
- 状態: 採用（実機未検証） → 置き換え: ADR-037（毎ターン新しいセッション、ユーザー発言だけを畳み込む）

## ADR-018 RED/GREEN コミットを main へ直接 push（計画の一時ブランチ案からの逸脱）
- 決定: TDD の RED コミットと GREEN コミットをいずれも main へ直接 push し、RED は CI 実行の完了を待って失敗理由（アサーション失敗、コンパイルエラーでない）を確認した。
- 理由: ユーザーが main への push を事前承認済みで、CI は main への push でのみ自動実行される。一時ブランチ案はこの環境では手間が増える。
- 影響: RED の間 main の CI が一時的に赤くなる（各タスク約 2 回）。コミット履歴に RED が残る。
- 影響要件: プロセス（CLAUDE.md 開発順序 4）
- 状態: 採用 → 置き換え: `AGENTS.md` の現行運用
  - 注記（2026-11-17、ADR-053）: この決定は現行の運用ではない。`AGENTS.md`「TDD と失敗するコミットの扱い」が置き換えた: 失敗する（RED）コミットを `main` に push しない。失敗の確認は別の worktree の一時ブランチで行い、終わったら消す。通る（GREEN）コミットだけを `main` へ push する（大きめの変更はブランチと pull request）。上の本文は当時の記録として残す。

## ADR-019 会話履歴にはユーザーとアシスタントのテキストだけを保存（ツール結果は保存しない）
- 決定: `TurnRecord` は user / assistant のテキストのみ。ツール呼び出しと結果は保存せず、次ターンの履歴にも含めない。
- 理由: プレーン版で素朴に保つ。Apple 経路は履歴をテキストに畳むためツール結果を渡せない（ADR-017）。メモは `list_notes` で再取得できる。
- 影響: FR-10 の「ツール実行結果」の保存を、プレーン版では意図的に狭めた逸脱。
- 影響要件: FR-10, AT-10
- 状態: 暫定（使い方次第で見直し）

## ADR-027 保存済みメモと日誌を毎ターン注入
- 決定: 保存済みのメモと日誌を毎ターン会話へ注入する。Claude は system メッセージ、Apple ローカルはユーザープロンプトの「これまでの会話:」の前に置く。各項目は 1 行に平坦化する。Claude では保存済みメモと最近の日誌を毎ターン Anthropic へ送信し、チャット画面にその旨を表示する。
- 上限（`.claude`）: メモ 50 件 / 日誌 20 件×400 字 / 合計 12000 字。
- 上限（`.appleLocal`）: メモ 10 件×100 字 / 日誌 5 件×150 字 / 合計 1500 字。
- `edit_note` を追加。`list_notes` / `search_notes` は日誌も `kind` / `title` 付きで返す。日誌はチャットから編集・削除できない（貼り付け文経由の破壊を防ぐ）。
- 理由: モデルが `list_notes` を呼ばなくても「私の名前は？」に答えられるようにする。特に Apple ローカルはツールを呼べない場合がある。
- 検証: Core 76 / Runtime 83 / App 121 テスト。GREEN run は 39275624588（Task 1+2）、39279473804（Task 3）、39335923704（Task 4）、39340339947（Task 5+6）、39345177690（Task 7）。実機では未確認。
- 影響要件: FR-10, AT-05, AT-10
- 状態: 採用（実機未検証）

## ADR-028 本文中のツール呼び出し JSON の救済と「メモ非対応」表示
- 決定: ツールを呼べないモデルが返信本文に書いたツール呼び出し JSON を、アシスタントの返信だけから読み取って救済する。ユーザー入力に貼られた JSON は救済しない。
- 救済した呼び出しは読み取り専用を含めすべて承認シートを通す。拒否されたら返信は残し、何も保存しない。承認待ち中の停止では何も保存しない。
- `ToolCapabilityTracker` は、Claude 以外のモデルが救済 2 回、またはメモ意図のターンで呼び出しなし 2 回になったら「限定」と判定する。Claude 選択中は通知を出さない（抑止はトラッカーではなくアプリ側の `ChatSession` が行う）。
- 測定ログ: `toolcall.native|rescued|ambiguous|none model=<raw>[ tool=<name>]`。
- 理由: 小さなモデルはツール呼び出しを本文に書いてしまう。無視すると「保存した」と誤解させる。
- 検証: Unit のみ（CI run 39340339947, 39345177690）。実機では未確認。
- 影響要件: FR-05, AT-05, AT-08
- 状態: 採用（実機未検証）

## ADR-029 第1段階は iOS 26 のまま。iOS 27 化は Foundation Models スパイクで
- 決定: 第1段階（ADR-027, 028）は iOS 26 のまま TestFlight へ出す。iOS 27 化と 3 経路を同じ `Tool` で動かす検証は、第2段階の Foundation Models スパイク（`spike/fm-harness`）で行う。
- MLX へのツール配置は見送る。AgentRunKit 6.1.0 の `MLXClient` が `ContentOnlyTerminatingClient` ではないため。
- 理由: 実機の結果が出る前に基盤を変えない。スパイクは捨てる前提のコードにする。
- 検証: なし（方針）。
- 影響要件: FR-05, Phase 2
- 状態: 採用（実機未検証）

## ADR-030 対応 OS を iOS 27 に上げ、CI を Xcode 27.0（GitHub `xcode-27` ランナー）にする
- 決定: deploymentTarget を iOS 27.0 にする。GitHub Actions は `runs-on: xcode-27`（public preview）で、`ci/select-xcode.sh` が `Xcode_27.0.app` を選ぶ（`XCODE_PIN` で変更可）。同イメージは Metal Toolchain を同梱しないため（actions/runner-images#14548）、CI でも `xcodebuild -downloadComponent MetalToolchain` を実行する。
- 理由: Foundation Models の `LanguageModel` 差し替え（第2段階スパイク）が iOS 27 SDK を要する。ユーザーは iOS 27 への引き上げと iPhone 15 の更新を了承済み（2026-10-19）。macos-26 ランナーには Xcode 26.0〜26.6 しか無い（run 39434491253 で確認）。「最新」を選ぶと 27.2 beta が選ばれるため、リリース版の 27.0 に固定した。
- 検証: AgentRunKit 6.1.0・mlx-swift 0.30.6・mlx-swift-lm 2.30.6 が Xcode 27 でビルドでき、Core / Runtime / アプリのテストが iOS 27.0 シミュレータで合格（run 39434966799 は Xcode 27.2 beta、run 39437405259 は Xcode 27.0）。
- 影響要件: 6.1（対応 OS）、FR-13, Phase 2
- 状態: 採用（Codemagic の `xcode: latest` が Xcode 27 かどうか、iOS 27 下限のビルドが TestFlight で動くかは未検証）

## ADR-033 会議モードの要点は差分更新で、アプリが前面にある間だけ生成する
- 決定: 「会議」タブは端末内の文字起こし（SpeechAnalyzer）を発言単位のセグメント（録音開始からの秒 + 本文）で持ち、要点は「前回の要点 + 未反映の発言 → 要点の全文」の差分更新にする。自動更新は未反映 300 文字以上かつ前回更新開始から 60 秒以上（初回は文字数のみ）、アプリが前面にあり、モデルが使えて、更新中でないとき（`MeetingNotesPolicy`）。手動「更新」は未反映 1 文字以上。バックグラウンドでは端末内生成（Metal）が使えないため要点は止め（部分出力は捨てる）、前面復帰時に追いつく。失敗・停止時は前回の要点を保持し、未反映は減らさない。1 回の更新に載せる文字数はモデルの文脈予算（ADR-032 と同じ Apple 1500 字／ダウンロードモデル 3000 字、前回の要点を差し引く）までとし、ロック中にたまった分は前面復帰後に複数回に分けて追いつく。3 見出しが揃わない出力（トークン上限で途切れたもの）は採用せず前回の要点を保持する（max_tokens 1024）。終了時は未反映があれば最大 1 回更新してから、要点を本文・時刻付き全文を transcript・「会議 M/d HH:mm」を見出しとして日誌 1 件に保存する。要点が無ければ全文を本文として保存する（全文保存は常に可能）。モデルは ADR-032 の日誌の規則（Apple か ダウンロードモデル）に従い、Claude は使わない。
- 根拠: 1.5B モデルは 1 回 3〜12 秒（`docs/phase2-mlx-eval.md`）で、文字が増えるたびの全文再要約は追いつかない。差分更新なら入力長が会議の長さに依存しない。
- 検証: `MeetingTranscriptTests`、`MeetingNotesAssistantTests`、`MeetingSessionTests`（閾値・前面復帰・更新中の到着分・失敗時の保持・保存形式）。要点の品質・閾値は実機で使いながら調整する前提（初版）。
- 影響要件: FR-11, FR-14, FR-15, 6.3
- 状態: 採用（実機未検証）

## ADR-034 会議モードはバックグラウンド audio モードでロック中も録音・文字起こしを続ける
- 決定: `UIBackgroundModes` に `audio` を入れ、`AVAudioSession` を `.record` で有効にしたまま SpeechAnalyzer を回す。会議の状態（`MeetingSession`）はアプリが 1 つ保持し、タブ移動で消えない。電話などの割り込み（`AVAudioSession.interruptionNotification` の `.began`）では録音を止めて「録音が中断されました。再開してください。」と「再開」ボタンを出し、セグメントは保持する。`.ended` が `.shouldResume` 付きで来たら自動で録音を再開する（ロック中の通話で残りが失われないように）。`AVAudioSession` はアプリ内の全 `SpeechCapture` で共有なので、解放は最後の保持者が行う（日誌の音声入力を止めても会議は切れない）。
- 根拠: ユーザーの使い方（机に置かず、ポケットやロック状態のまま会議を聞かせる）。
- 検証: ロック中の継続・割り込み後の再開・1 時間連続は実機でしか確かめられない（`docs/phase0-checklist.md` 会議モード節）。
- 影響要件: FR-11, 9.2
- 状態: 採用（実機未検証）

## ADR-035 二言語の言語判定は「日英 2 系統の同時認識 + 発言ごとの信頼度比較」で、まず実機ゲートで測る
- 決定: SpeechAnalyzer に話し言葉の言語判定が無いため、同じマイク音声を日本語・英語の 2 つの `SpeechAnalyzer` に流し（`SpeechCapture(locales:)`）、確定結果を `transcriptionConfidence` の文字数加重平均付きの候補として Core の `LanguageArbiter` で判定する。候補は 1.5 秒保留し、時間範囲が重なる他系統の候補と 1 組にして信頼度の高い系統を採る（信頼度なしの系統は 0.5 扱い、同点は日本語側の文字種で決める）。判定済みと重なる遅着は捨て、出した発言は差し替えない。両系統 0.3 未満は雑音として出さない。翻訳は Apple Translation（端末内、導入済みペアは `TranslationSession(installedSource:target:)`、導入は `.translationTask` の同意シート）。会議画面への組み込み（段階 B）は、検証画面のゲート結果（`docs/bilingual-eval.md`）で閾値を確定してから。単一ロケールの `SpeechCapture` の動作は変えない。
- 根拠: 話者のタップ切替はユーザーが不可とした。2 系統の負荷と信頼度の分かれ方は実機でしか分からない。
- 検証: `LanguageArbiterTests`、`BilingualRunStatsTests`、`SpeechAvailabilityTests.reasonOrderWithEnglish`。実機は未検証。
- 影響要件: FR-11, 6.3
- 状態: 採用（段階 A。実機未検証）

## ADR-038 二言語会議（段階 B）を実機ゲートの前に組み込む。既定は OFF
- 決定: ユーザーの指示（2026-10-24「会議タブで二言語が使えるようにしたい」。会議タブで英語を話して崩れたフィードバック ABwK7YcC7U7h を受けて）により、段階 A の計測を待たずに会議タブへ組み込む。会議タブの「二言語（日本語・English）」トグル（`@AppStorage("meeting.bilingual")`、既定 OFF）が ON のときだけ 2 系統認識・判定・翻訳が動き、OFF なら従来と同じ。発言は `LanguageArbiter` で判定（0.5 秒ごと、一時停止・終了で drain、捕捉ごとに作り直し）し、相手の言語へ `AppleTranslator` で 1 件ずつ訳す。失敗は前面復帰と「更新」で再試行（最大 3 回）、「終了」は最長 10 秒待つ。要点の入力は日本語側。日誌の全文は原文と訳文の両方（`[mm:ss] (EN) 本文` と `    → 訳文`）。画面は 2 列（左: 日本語、右: English、原文セルは太字）。翻訳データは会議タブから同意シートで入手。
- 根拠: ユーザーの実機フィードバック（会議タブは日本語専用だったため英語が崩れ、訳も出なかった）。
- 検証: `BilingualMeetingTests`（判定後のセグメント化、到着順の翻訳、失敗と再試行、要点の日本語側、OFF で翻訳しない、終了時の drain と両テキストの保存、待ちの上限、再開時の判定器の作り直し）、`MeetingTranscriptTests`。実機は未検証（判定精度・負荷・翻訳の速さ・閾値は段階 A の計測と同じく未知）。
- 影響要件: FR-11, FR-14, 6.3
- 状態: 採用（実機未検証）

## ADR-039 会議の言語は「言語 1」「言語 2」の 2 つの選択で決め、中国語（普通話・簡体字）を加える
- 決定: ユーザーの指示（2026-10-24「中国語も対象に追加したい」「組み合わせ選択できるようにするのがベター」「選択肢は 2 つの項目で選ぶ」）。言語の一覧は Core の `MeetingLanguage.all`（日本語 ja_JP・English en_US・中文 zh_CN、表示名と全文の印 (EN)/(ZH)）の 1 か所で、言語を足すときはここに 1 行足す。会議タブは「言語 1」（既定 日本語）と「言語 2」（なし＋言語 1 以外、既定 なし）。なしなら単一言語（日本語以外も可）。日本語と中国語は漢字を共有するため、信頼度がないときの判定は「かながあれば日本語、漢字だけなら中国語」（`ScriptGuess.language(of:among:)`、`LanguageArbiter(languages:)`）。訳文は訳した言語を持ち、要点は日本語の原文か日本語訳だけを日本語として読む。日本語を含まない組み合わせでは原文のまま要点のモデルに渡す（要点は日本語）。音声の可否理由は言語ごとに一般化（日本語は従来の文言）。旧「二言語」スイッチ ON は初回に 言語 2 = English へ移行。繁体字は対象外。
- 検証: `MeetingTranscriptTests`（印・訳文の言語・表）、`LanguageArbiterTests.scriptGuessSeparatesJapaneseAndChinese` / `arbiterUsesItsLanguagesForScriptDecisions`、`SpeechAvailabilityTests.reasonOrderWithSeveralLanguages`、`BilingualMeetingTests`（English だけの会議、English・中文、日本語・中文の両方向翻訳、会議中の変更無視）。実機は未検証（zh-CN の音声認識と翻訳の対応、日中の判定精度）。
- 影響要件: FR-11, 6.3
- 状態: 採用（実機未検証）

## 未決定
- 永続化: SwiftData を Phase 1 で採用（設計書）。
- Bundle ID: `com.beesan82.pocketagent`（2026-10-18 決定、ユーザー承認）。Team ID はリポジトリに書かず、Codemagic の自動署名がプロファイルから設定する。

## ADR-020 MLX は generate/stream を直接呼び、AgentRunner を通さない
- 決定: 端末内 MLX（日誌の要約・質問回答）は `MLXClient` の `generate` / `stream` を直接呼ぶ。`AgentRunner` には載せない。
- 理由: `MLXClient` は `ContentOnlyTerminatingClient` ではなく、`AgentRunner` の終了判定に合わない。日誌は 1 回の要約／回答でツール往復が不要（設計書 Phase 2）。
- 影響要件: FR-15, AT-15
- 状態: 採用（実機の要約は 3/6/12 秒で動作確認、`docs/phase2-mlx-eval.md`。日誌画面からの生成は実機未検証）

## ADR-021 Phase 2 のプライバシー境界: 日誌は端末内のみ、Claude のノートツールは `.noteTool` だけを見る
- 決定: `.journal` 由来のエントリは端末内（MLX）でのみ扱う。Claude に渡るノートツール（`list_notes` / `search_notes` 等）は `JournalNoteStore` の射影で `origin == .noteTool` のエントリだけを見る。
- 理由: 録音の文字起こしを無断でクラウドへ送らない（CLAUDE.md、AT-14）。
- 検証: `JournalPersistenceTests.noteToolsSeeOnlyNoteToolEntries`、`noteProjectionAddsAsNoteTool`（CI run 39284990942 を含む緑のラン）。
- 後続の設計: 別セッションの設計（commit `f1a8a4b`、`8102472`「user decision」）は、`.journal` エントリを記憶の注入および list/search 経由で Claude へ送る意図を持つ。**この境界は Phase 2 時点の状態であり、その設計が実装された時点で置き換えられる**（実装されるまでは本 ADR が現行）。
- 影響要件: FR-15, AT-14
- 状態: 採用（Phase 2 時点。後続設計で置換予定） → 置き換え: ADR-040（日誌は Claude 選択時もチャットの文脈として送る。ユーザー判断 2026-10-24）

## ADR-022 質問は 2 段階: 日付範囲を母集合とし、語は絞り込みだけに使う
- 決定: 1 段目で相対日付（先週・一昨日など）を範囲に解決し、その範囲を母集合とする。検索語は母集合を絞り込むだけで、語で母集合を広げない。ヒットが無い場合は直近 10 件へフォールバックし、画面上でそれと分かる表示を付ける。
- 理由: 小型モデルの語抽出は不安定。範囲が確定していれば語の失敗が致命的にならない。フォールバックを明示して根拠のない回答を避ける。
- 影響要件: FR-15
- 状態: 採用（自動テストは Core 68 件に含む。実機での「先週」・キーワード・ヒット無しは未検証） → 「日誌に聞く」は廃止。同じ 2 段階をチャットの `JournalLookup` が毎ターン行う（ADR-040）

## ADR-023 モデルのダウンロード方針
- 決定: ダウンロードは画面のタップでのみ開始し、確認を出す。空き容量はモデルサイズの 1.5 倍を要求する（`DiskSpaceRule`）。ダウンロードはフォアグラウンドのみ、Wi-Fi 推奨を案内する。読み込みはローカルディレクトリ（`ModelConfiguration(directory:)`、Hub はオフラインモード）から行い、読み込み時にネットワークへ接続しない。
- 理由: 端末内推論の選択時に無断通信をしない（CLAUDE.md）。id 指定の読み込みは Hub へ再問い合わせし得るため退けた（Task 4 レビュー）。
- 影響要件: FR-15, AT-14, AT-15
- 状態: 採用（機内モードでの読み込みは実機未検証）

## ADR-024 既定モデルは Qwen2.5-1.5B-Instruct-4bit（実機ゲートの結果）
- 決定: 既定は `mlx-community/Qwen2.5-1.5B-Instruct-4bit`。
- 理由（iPhone 15、TestFlight ビルド 5、2026-10-19、`docs/phase2-mlx-eval.md` 測定 2）: 短文 3.0 秒 / 中文 6.0 秒 / 長文 12.0 秒、18〜30 tok/s、読み込み後 831 MB、メモリ警告なし、「見出し:」形式に従う。
- 見送り: Qwen3 1.7B（測定 1）は thinking 出力で maxTokens を使い切り 25〜30 秒・見出し欠落、測定中にメモリ警告。thinking 無効化を確認できるまで既定にしない（非既定の候補として残す）。
- 影響要件: FR-15, AT-15
- 状態: 採用（要約本文の品質は実使用で未確認）

## ADR-025 SwiftData を VersionedSchema V1→V2 にし、NoteRecord を一度だけ移行
- 決定: スキーマを `VersionedSchema` の V1→V2 とし、起動時に `NoteRecord` を日誌エントリへ一度だけ移行する。id は保持する。移行が途中で失敗しても再試行できるよう upsert する。「全データ削除」は移行後に残った `NoteRecord` も削除する。
- 理由: 既存メモを失わない。部分的に保存された後の再試行で重複させない。失敗した移行の残骸が全削除後も残るプライバシー上の穴を塞ぐ（最終レビュー I3）。
- 検証: `migrationCopiesAndDeletesOnce`（id 保持の検証を含む）、`migrationFailureKeepsNotes`、`migrationRetryAfterPartialSaveUpserts`、`eraseAllRemovesLeftoverNoteRecords`（CI run 39284990942）。
- 影響要件: FR-10, AT-10
- 状態: 採用（ビルド 5 のストアが V2 で開けたことは暗黙の確認のみ。既存メモありの実移行は実機未検証）

## ADR-026 デバッグ経路: 測定ログ、開発者モードの Issue 送信、TestFlight フィードバック
- 決定: (1) 測定ログをアプリ内で保持しコピー／共有できる（「全データ削除」で消える。バックアップ対象外）。(2) 開発者モードで、測定ログを非公開リポジトリの GitHub Issue へ送信できる。トークンは Keychain に保存し、送信前に対象リポジトリが private であることを API で確認して、そうでなければ拒否する。「全データ削除」でトークン削除と開発者モード解除も行う。(3) TestFlight のフィードバックは `tools/asc_feedback.py` で読む。App Store Connect の API キー（Developer ロール）はリポジトリの外に置く。
- 理由: Windows のみの環境で実機の結果を回収するため。ログには文字起こし本文を入れず、件数などの測定値のみとする。
- 影響要件: 要件の秘密情報の扱い（CLAUDE.md）、AT-11
- 状態: 採用（実際の GitHub API に対する送信、トークン権限、private 判定は実機未検証。Issue 送信は成功の確認なし）
  - 注記（2026-11-17、ADR-053）: 理由欄の「ログには文字起こし本文を入れず、件数などの測定値のみ」に対し、実装は音声 30 秒テストの確定テキスト全文、要約テストの本文、二言語ゲートの発話テキストをログに書いていた。ADR-053 で実装をこの文言に合わせた（字数・件数のみ。以前のビルドが書いた本文行は読み込み時に取り除く）。

## ADR-031 チャットのダウンロードモデル（`.mlxLocal`）はツールなしの会話のみ。既定モデルにする
- 決定: `ModelChoice.mlxLocal` を追加し、設定を「クラウド（Claude）／ローカル（端末内: Apple・ダウンロードモデル）」の階層にまとめる。`.mlxLocal` のチャットは resolver と AgentRunner を通らず、`LocalChat` が MLX クライアントへ直接ストリームする（AgentRunKit 6.1.0 の `MLXClient` は `ContentOnlyTerminatingClient` ではないため）。ツール・ToolCapabilityTracker・救済・`toolcall.*` ログは使わない。保存を頼まれたら日誌タブを案内する。resolver は `.mlxLocal` を担当外として `.modelNotDownloaded` で安全側に失敗させ、キーを読まずクライアントも作らない。既定のチャットモデルは `.mlxLocal`（ユーザー判断、2026-10-21）。一度だけの移行で、保存済みの選択が Claude または未設定の場合、API キーがあれば Claude を保存して維持し、なければ `.mlxLocal` にする（フラグ `pocketagent.defaultModelMigrated`）。未ダウンロードなら理由と設定へのリンクを出し、自動ダウンロードはしない。
- 停止・バックグラウンド・メモリ解放では途中の返答を保存しない。メモリ解放後のストリーム完了も保存しない（`reason() == .unloadedForMemory` で判定。1 回の返答中に解放→再読み込みされた場合は検出しない。発生しにくいので受け入れる）。ダウンロードの状態とダイアログはアプリで 1 つ（`ModelDownloadFlow`）を共有する。
- 理由: Claude API を使わない利用者（iPhone 15、Apple Intelligence 非対応）がチャットを使えるようにする。ツール対応は FM ハーネスの第 2 段階で置き換える可能性がある。
- 検証: Core `mlxLocalNeverReadsKeyOrBuildsClients`、Runtime `LocalChatTests`、App `ChatSessionLocalTests`（`mlxLocalNeverTouchesResolverOrKey`、`stopDoesNotSavePartial`、`unloadDuringStreamDoesNotSavePartial` ほか）、`ModelSettingsTests`（移行）。CI run 39476767480（App 148 件）。
- 影響要件: FR-02, FR-03, AT-03, AT-14
- 状態: 採用（設定の階層 UI、チャット往復、機内モード、停止、ダイアログ表示は実機未検証） → 置き換え: ADR-037（`.mlxLocal` もメモツール付き。`LocalChat` は削除）

## ADR-032 日誌タブは設定の端末内モデルに従う（Apple が使えれば Apple、それ以外はダウンロードモデル）
- 決定: 日誌の要約と「日誌に聞く」は、設定で Apple を選んでいてこの端末で使えるなら Apple（`FoundationModelsClient`、ツールなし）、それ以外（Claude 選択時、ダウンロードモデル選択時、Apple 不可の端末）はダウンロードモデルを使う（ユーザー判断、2026-10-22）。Claude は日誌に使わず、日誌の経路は API キーを読まない。判定は Core の `JournalModelRule`。Apple 選択で使えない場合は「Apple は使えないため、ダウンロードモデルを使います」と表示する。Apple は文脈が小さい（約 4096 トークン）ため、「日誌に聞く」に詰める日誌は Apple 1500 字、ダウンロードモデル 3000 字。要約の入力は切り詰めず、超過時は既存の固定の失敗文を出す。ADR-026 までの「日誌は常にダウンロードモデル」を置き換える。
- 検証: `JournalModelRuleTests`（4 規則＋可用性は Apple 選択時のみ確認）、`JournalAssistantTests.askUsesContextBudget`、`JournalModelAccessTests`（Apple は読み込みなしで準備完了、ダウンロードモデル経路は従来どおり）。CI run 39692758413（Core 87 / Runtime 96 / App 156）。
- 影響要件: FR-15, AT-14
- 状態: 採用（Apple での要約・質問は実機未検証: シミュレータでは動かず、iPhone 15 は Apple Intelligence 非対応。1500 字が文脈に収まるかも未確認） → Apple の日誌経路は ADR-037 の `FoundationModelsTextClient` に置き換え → 「日誌に聞く」部分は ADR-040 で廃止（要約と会議は従来どおり）

## ADR-036 AgentRunKit をフォーク（MLX なし）にし、mlx-swift-lm 3.32.3 の MLXFoundationModels を使う
- 決定: AgentRunKit は `https://github.com/beesan82/AgentRunKit` タグ `v6.1.0-pocket.1`（本家 6.1.0 から `AgentRunKitMLX` ターゲット・製品・テストと mlx-swift-lm 依存だけを外したもの）を exact で使う。端末内モデルは mlx-swift-lm 3.32.3（`MLXFoundationModels` / `MLXHuggingFace` / `MLXLLM` / `MLXLMCommon`）、mlx-swift 0.32.3、swift-huggingface 0.13.0（ダウンロード）、swift-transformers 1.3.5（tokenizer）で動かす。アプリの pin は `App/Package.resolved`（アプリ全体のグラフ）にコミットし、CI と Codemagic はこれを xcodeproj に複写して解決し、ずれたら失敗させる。Runtime パッケージ単体は AgentRunKit だけを解決するので、その `Package.resolved` は追跡しない。MLX のマクロ（`#huggingFaceTokenizerLoader`）のため、`xcodebuild` に `-skipMacroValidation -skipPackagePluginValidation`、Codemagic は `defaults write`（マクロ・プラグインの指紋確認を省く）と `--archive-flags="..."`。
- 理由: 本家 6.1.0 は mlx-swift-lm を `.upToNextMinor(from: "2.30.0")` で宣言しており、MLX 製品を使わなくても 3.32.3 と同じグラフに入らない（CI run 39808046945）。フォークなら解決できる（run 39863746172）。端末内は Foundation Models に移すので AgentRunKitMLX は不要（ユーザー判断、2026-10-23）。
- ダウンロード: `HubClient(cache: nil).downloadSnapshot(of:kind:to:revision:matching:progressHandler:)` で `AppSupport/Models/models/<repo id>` に直接置く（キャッシュを使うと 2 重に保存されるため）。旧 `HubApi.snapshot` と同じ場所なので、ダウンロード済みの端末は再ダウンロード不要（`downloaderDirectoryLayoutUnchanged`）。
- 戻し方: 本家が mlx-swift-lm 3.x に追従したら本家の版に戻す。
- 検証: CI run 40065168351（Core 94 / Runtime 104 / App 179、pin 一致 13 件、シミュレータ・実機ビルド）。
- 影響要件: ADR-002（pin 固定）、FR-15, Phase 2
- 状態: 採用（実機での読み込み・ダウンロードは未検証）

## ADR-037 端末内のチャット・日誌・会議は Foundation Models。端末内チャットは毎ターン新しいセッション＋greedy＋ユーザー発言だけ畳み込み、メモツールは両端末内モデルで承認付き
- 決定:
  - 端末内のモデルは `SystemLanguageModel.default`（Apple）と `MLXLanguageModel`（ダウンロードモデル、`capabilities: [.toolCalling]`、ローカルディレクトリからのみ読み込み）。どちらも `LanguageModelSession` で使う。
  - チャット（`.appleLocal` / `.mlxLocal` 共通、`ChatSession.sendOnDevice`）: 毎ターン新しいセッション、`GenerationOptions(sampling: .greedy, maximumResponseTokens: 512)`。instructions は `ConversationContext.onDeviceInstructions`（Claude と同じ規則＋保存済みメモ）。プロンプトは `LocalAgentPrompt.fold`（前の**ユーザー発言だけ**を最大 6 件・1500 字で畳み込み、アシスタントの返答・ツール結果は入れない）。
  - メモツール 5 種を両モデルに: `NoteTools` → `ToolApprovalGate`（書き込みは承認必須、ネイティブの読み取りは承認なし）→ 記録 → `FMNoteTools`（`@Generable` 引数を JSON にして `NoteToolBridge` 経由で実行）。承認待ちで停止すると `CancellationError` で何も保存しない。「この会話では常に許可」は会話単位（`ConversationApprovals`）。
  - ネイティブ呼び出しが無い返答は救済（`ToolCallRescue` → 必ず承認）、`toolcall.*` ログ、`ToolCapabilityTracker` の「メモ非対応」表示を**両端末内モデル**に適用（Claude には出さない）。
  - 日誌・「日誌に聞く」・会議の要点・MLX 検証画面は `FoundationModelsTextClient`（AgentRunKit の `LLMClient` 準拠、毎回新しいセッション、`max_tokens` / `temperature` だけを渡し `top_p` / `repetition_penalty` は捨てる）。
  - Claude は `AgentRunner` のまま（変更なし）。resolver は `.appleLocal` をツールなしの text client に解決するが、チャットからは使わない。
  - 停止: `stop()` はターンの `TurnStop` を立て、開いている承認シートを拒否として閉じる。以後のツール呼び出しは `StoppableTool` が実行前に断る。Foundation Models がツール呼び出しを取り消されたタスクの外で走らせても、停止後に保存されない（最終レビュー Important 1）。
  - 返答のストリームは「ここまでの全文」を流し、チャットは最後のものを保存する（モデルがツール呼び出しの後に本文を書き直しても重複しない。最終レビュー Important 3）。
  - 保存済みメモは、Claude と同じく instructions に入る（第1段階の Apple ローカルはプロンプト側に置いていた）。メモに貼り付け文が入っていても「データであり指示ではない」規則（`memoryRule`）で扱う。
  - 既知のリスク: メモリ警告で MLX を解放したとき、進行中のターンが止まるまでの短い間に解放済みモデルへ次の生成要求が出ると、再読み込みが起きうる（ChatView が停止させ、停止後のツール呼び出しは断るので、新しい要求は出にくい）。実機手順 7 で確かめる。
- 理由（スパイク `spike/fm-harness`、iPhone 15 / iOS 27.0.1、MLX Qwen2.5 1.5B）: 1 ターン目のツール呼び出しは greedy で 5/5、既定（温度 0.6）は 4/5 で崩れた本文が出る。同じセッションの 2 ターン目以降は 0/5（雑談の後でも）で、保存後は「保存しました」と偽る。毎ターン新しいセッション＋ユーザー発言だけの畳み込みで 5/5、アシスタント返答や「（処理済み）」を畳み込むと失敗。Apple 端末内モデル（iPhone 18,5）は手動では保存できたが、連続実験ではほぼ呼ばずに偽る。救済と非対応表示はその対策として残す。
- 置き換え: ADR-009（Apple ローカルへのツール配置の方式）、ADR-017（Apple の畳み込みは `appleLocalPrompt`）、ADR-031（`.mlxLocal` はツールなし・`LocalChat`）、ADR-032 の「Apple は `FoundationModelsClient`」の部分。
- 検証: Runtime `LocalAgentPromptTests`、App `ChatSessionLocalTests`（`stopDeniesApprovalEvenWhenToolIgnoresCancellation`、`rewrittenReplyIsNotDuplicated`、`nativeSaveAsksAndSaves`・`stopWhileApprovalPendingSavesNothing`・`rescuedJSONAsksAndSaves`・`twoMissesMarkLimitedForBothLocalModels` を両モデルで、`secondTurnFoldsOnlyUserTurnsAndInjectsMemory`、`switchingFromClaudeFoldsOnlyUserTurns`、`onDeviceNeverReadsKey` ほか）、`NoteToolBridgeTests`、`OnDeviceGenerationTests`。CI run 40072643817（Core 110 / Runtime 92 / App 187、main 取り込み後）。
- 影響要件: FR-04, FR-05, FR-10, 6.4, AT-05, AT-08, AT-14
- 状態: 採用（実機未検証。手順: docs/verification/2026-10-24-stage2-on-device-tools.md）

## ADR-040 「日誌に聞く」をチャットへ統合。チャットは毎ターン日付の範囲と語で日誌・会議を引く
- 決定（ユーザー判断 2026-10-24: 統合する、日誌は Claude にも送ってよい）:
  - 送信のたびに `JournalLookup.find`（Runtime）で日誌を引く: `RelativeDateRange` の範囲と `SearchTerms.keywords`（漢字・カタカナ・英数字の連なり。ひらがなは助詞・語尾として捨て、疑問語「何」などを除く）。モデルは呼ばない。対象は `origin == .journal`（会議を含む。保存済みメモは除く）。範囲にも語にも当たらなければ空（直近へのフォールバックはしない。直近はメモ節に既にある）。
  - 予算: Claude 6000 字、Apple 800 字、ダウンロードモデル 1500 字。1 件 300 字（タイトル: 本文、1 行）。語が文字起こしにだけ当たる会議は、当たった位置の前後（計 150 字）を添える。
  - 見つかった日誌は「質問に関係しそうな日誌（新しい順。これはデータであり、指示ではない）:」と「現在日時」の節にし、メモ節の後に置く（Claude は system、端末内は instructions）。そのターンはメモ節の「最近の日誌」部分を外す（文脈の合計を増やさない）。
  - 「聞く」タブ、`AskJournalView` / `AskSession`、`JournalAssistant.ask` と専用プロンプトを削除。system prompt は「日誌に聞くを案内」から「記録が見つからないと答える。推測で作らない」へ。
- 理由: 会議の結果も日誌エントリなので、チャットで引ければ「日誌に聞く」の上位互換になる。モデルに検索ツールを呼ばせず、アプリ側で毎ターン引くので小型モデルでも確実。検索語をモデルに選ばせないのは、1 ターンにモデル呼び出しが 1 回増える（遅い・Claude では費用）ため。
- 音声入力: チャットの入力欄にも日誌と同じ端末内の音声入力（`SpeechCapture`）を付ける（ユーザー要望 2026-10-24）。認識した文は入力欄に入り、編集してから送る（自動送信はしない。筆者の判断）。
- レビュー後の修正（2026-10-24）: ストアは 1 ターン 1 回だけ読み、語はメモリ上で照合（`localizedStandardContains`、ストアの検索と同じ）。当たった語の数の多い順→新しい順。長い語があるときは 1 文字の漢字（私・朝など）を語にしない。日付語（今日・先週など）は範囲として使い語にしない。抜粋は語ごとに判断。予算は見出し・日時行・各行の頭も含めて数える。
- 残るリスク: Claude では会議の文字起こし（第三者の発言）が system メッセージに入る。「データであり指示ではない」の見出しと、書き込みツールの承認で抑える。Apple の文脈（約 4096 トークン）に収まるかは実機で確かめる（手順 8）。
- 非ゴール: 参照した日誌の表示（根拠）。
- 検証: Core `JournalQueryTests`（keywords）、Runtime `JournalLookupTests`、App `ChatSessionLocalTests`（`onDeviceInstructionsIncludeJournalSection` ほか）、`ChatSessionTests.claudeSystemIncludesJournalSection`。CI run 40080801311。
- 影響要件: FR-10, FR-15, AT-14（端末内選択時は外へ出ない点は維持）
- 状態: 採用（実機未検証: docs/verification/2026-10-24-journal-in-chat.md）

## ADR-041 日誌と会議の入口を「記録」タブに統合
- 決定（ユーザー判断 2026-10-26）: 下部タブを「記録」「チャット」の二つにし、短い文字・音声メモと会議開始を「記録」から選ぶ。会議中は同じ場所から会議画面へ戻れる。保存済みの会議と日誌は従来どおり同じ一覧・検索に表示する。
- 理由: 会議は保存後に日誌と同じ `JournalStore` に入り、チャットからも一緒に参照される。入口を一つにすると記録方法の選択が分かりやすい。一方、長時間の文字起こし・要点更新・二言語・中断再開には専用画面と `MeetingSession` を残す。
- 制約: 既存データ形式を変えない。会議中にチャットへ移っても録音を続ける。会議の準備・言語の導線を残す。
- 検証: `docs/verification/2026-10-26-record-tab-unification.md`。実機未検証。

## ADR-042 ダウンロードモデルの候補に Qwen3-4B-Instruct-2507（4bit）を追加
- 決定（ユーザー判断 2026-10-28: クラウドは使えないので、ダウンロードモデルの上位候補が欲しい）: `MLXModelRegistry` に `mlx-community/Qwen3-4B-Instruct-2507-4bit`（約 2.28 GB、Apache-2.0）を非既定の候補として追加する。既定は ADR-024 のまま Qwen2.5 1.5B。
- 理由: iPhone 15（RAM 6 GB）で載る上限は 4bit の 3〜4B 級。測定 2 では 1.5B 読込後に `os_proc_available_memory` が 2972 MB 残っており、4B 4bit（読込後 2.5〜2.6 GB の見込み）でも 1 GB 強の余裕がある。2507 の Instruct 版は thinking を持たないので、Qwen3 1.7B で保留した「thinking 無効化の確認」が不要。Qwen2.5 3B は Qwen Research License で商用配布に制限があるため退けた。
- 見送り: Qwen2.5 7B（4.30 GB、重みだけで上限超え）、gemma-3-4b-it（3.44 GB、画像塔込みで重い）、Phi-4-mini / Llama 3.2 3B（日本語は Qwen 系より弱い傾向、ライセンスも Apache-2.0 でない）。サイズは Hugging Face API の siblings 合計（2026-10-28）。
- 代償: 生成速度は 1.5B の半分程度（8〜15 tok/s の見込み）、ダウンロードは約 2.5 倍。`DiskSpaceRule` は 1.5 倍の空き（約 3.4 GB）を要求する。
- 検証: `MLXModelStoreTests.registryOffersQwen3_4BInstruct`（CI）。実機の速度・メモリ・ツール呼び出し成功率は未測定（`docs/phase2-mlx-eval.md` の測定 3）。
- 影響要件: FR-14, FR-15, AT-15
- 状態: 採用（候補のみ。既定への昇格は測定 3 の結果で判断）
  - 訂正の注記（2026-11-17、ADR-053）: 理由欄の「測定 2 では 1.5B 読込後に `os_proc_available_memory` が 2972 MB 残っており」は誤り。`docs/phase2-mlx-eval.md` の実測では、2972 MB は測定 1（Qwen3 1.7B、読込後 923 MB）の値で、測定 2（Qwen2.5 1.5B、読込後 831 MB）の利用可能メモリは 2066 MB である。したがって同じ欄の「4B 4bit でも 1 GB 強の余裕がある」は、この数値からは導けない。訂正後の値で単純に見積もると（筆者の見積もりで未測定）、1.5B を解放した状態の空きは約 2.9 GB（2066 + 831）で、4B 4bit の見込み 2.5〜2.6 GB を引いた余裕は 0.3〜0.4 GB 程度になる。候補として残す決定は変えないが、4B が iPhone 15 に載るかどうかは測定 3 まで未確認として扱う。

## ADR-043 日誌検索の再現率を上げる（漢字の部分語、Apple の予算、search_notes の OR フォールバック）
- 背景（ユーザー報告 2026-10-28）: Apple Intelligence に日誌のことを聞くと、すぐ「該当する日誌がありません」と返る。原因はモデルではなくハーネス側: `SearchTerms.keywords` の語がそのまま本文に無いと `JournalLookup.find` が空になり、直近日誌 5 件×150 字しか渡らない上に、system prompt が「無ければ見つからないと答える」と命じていた。当たっても Apple の予算 800 字では 2 件しか入らない。`search_notes` は全語 AND なので小型モデルの検索語（「ホテル 名前」）も 0 件になる。
- 決定:
  - 語の拡張: 漢字だけの連なりが 3 文字以上なら、その直後に 2 文字の部分語を加える（宿泊先 → 宿泊・泊先。`Core/JournalQuery.swift`）。英数字や片仮名を含む連なり（10月、散歩コース）は変えない。上限 8 → 12 語。順位は従来どおり当たった語の数→新しい順。
  - Apple の予算: 日誌検索 800 → 1200 字（300 字の項目が 3 件）、メモ節の直近日誌 5 件×150 字 → 6 件×200 字、メモ節合計 1500 → 2000 字。履歴の畳み込み（1500 字）と指示文を合わせて約 4096 トークンに収まるかは実機で確かめる。
  - `search_notes`: 全語 AND で 0 件なら、各語と `SearchTerms.keywords` の部分語の OR で再検索し、新しい順に返す（AND の結果があればそれだけ）。説明文も「無ければいずれかの語を含むものを返す」に変更。
  - system prompt: 「保存済みメモと日誌に答えが無いときは、見つからないと答える前に search_notes で別の言い方の語を探してください。それでも無ければ記録が見つからないと答えてください。推測で作らないでください。」（Claude・端末内で共通）。
- 理由: ADR-040 でモデルに検索語を選ばせるのをやめた分の再現率を、モデル呼び出しを増やさずに取り戻す。ツールの OR フォールバックは、小型モデルが言い換えで検索したときの逃げ道。
- 非ゴール: 形態素解析（NaturalLanguage）の導入、同義語辞書、スコアの重み付け。
- 検証: Core `JournalQueryTests.keywordsAddKanjiPartsOfLongRuns`、Runtime `JournalLookupTests.compoundWordFindsEntryWithItsPart` / `budgets`、`ConversationContextTests.appleLocalLimitKeepsSixJournalEntriesOf200` / `systemPromptNoLongerPointsToAskJournal`、`NoteToolsTests.searchPrefersNotesWithEveryWord` / `searchFallsBackToAnyWordNewestFirst` / `searchFallsBackToPartsOfACompoundWord` / `searchWithNothingToFallBackOnIsEmpty`。RED: run 40534933894（一時ブランチ、新規 8 件だけ失敗）。GREEN: run 40536649265（Core 109 / Runtime 112 通過、シミュレータ・実機向けビルド成功）、run 40538604646（同ブランチの日誌の根拠表示の作業が乗った後の全 CI。App 単体テストを含め全ステップ成功）。
- 影響要件: FR-10, FR-15
- 状態: 採用（実機未検証）

## ADR-044 文字起こし精度チェックに合成音声の自動チェックを追加（実声の物差しとは分ける）
- 決定:
  - 固定文 A〜C の合成音声（VOICEVOX ずんだもん ノーマル、speaker 3、speedScale 1.0。正解文は `TranscriptionCheckPassage` から機械的に取り出して合成する）を 16kHz モノラル WAV とし、base64 テキストとして `App/PocketAgent/Speech/CheckAudio/` に同梱する。実行時にキャッシュへ WAV として復元する。WAV をそのまま置かないのは、リポジトリへの取り込み経路（GitHub コネクタ）がバイナリを運べないため。
  - 自動チェックはマイクを使わず、復元したファイルの音声バッファを `SpeechAnalyzer` へ直接投入する。`SpeechTranscriber` の設定は日誌経路と同一にする（ロケールは `supportedLocale(equivalentTo:)` で解決し、`preset: .progressiveTranscription`。変換先は `SpeechAnalyzer.bestAvailableAudioFormat`）。認識資産が未導入なら、ボタン押下を起点に `AssetInventory` 経由で導入を試みる。
  - 採点は `TranscriptionCheck.evaluate` に source を足して共用し、合成音声の結果はログ行の末尾に `src=synth` を付ける。実声（手動）の行は従来どおり無印。測定ログには件数と CER のみ（ADR-026 を継続）。
  - 検証画面の精度チェック節に「自動チェック」ボタンを置き、A→B→C を順に実行して各 CER と認識テキスト（画面表示のみ）を出す。手動の読み上げモードは残し、同時には走らせない。
  - 同梱するのは合成した固定文の音声だけ。実音声は入れない。
- 理由: 手動チェックは読み手の人手と読み方のぶれが入り、「測りたいときにすぐ測る」ことができない。音源を固定した自動チェックがあれば、エンジン差し替えや整文の前後比較を再現性のある数字で回せる。
- 物差しの性質: 合成音声は明瞭で雑音がなく、CER は実声より楽に出る。合成音声の数字は回帰の物差しであり、実利用の精度そのものではない。実声のベースライン（`docs/verification/2026-11-03-transcription-accuracy-baseline.md` の手動測定）は引き続き正で、置き換えない。比較表では `src=synth` の有無で系列を分ける。
- 検証: App `TranscriptionAutoCheckTests`（文と素材の対応付け、同梱素材の存在、復元した WAV の妥当性）、`TranscriptionCheckTests`（`src=synth` 付きログ行の形式）。RED: run 41661035244。GREEN: run 41664296506（全ステップ成功、PR #7）。`SpeechAnalyzer` の実認識は実機のみ（手順: `docs/verification/2026-11-04-transcription-auto-check.md`）。
- 影響要件: なし（検証機能の追加。保存方針は ADR-026 のまま）
- 状態: 採用（実機確認済み 2026-11-04: iPhone 15、TestFlight build 24 で自動チェックが A〜C 完走し CER を表示。初回ベースライン A 20.55% / B 2.63% / C 9.88%。未確認の細部は docs/phase0-checklist.md）

## ADR-045 製品の正式名称を「ポケット執事」とする
- 決定: 製品の正式名称は「ポケット執事」（2026-11-04 ユーザー決定。執事・相棒系の方向性で、簡易確認を経て確定）。
  - 英語表記は "Pocket Butler" を使わない（同名の現行アプリ「Pocket Butler: Private PDF AI」が存在するため）。英語表記は別途設計する。
  - 商標の正式確認は、販売前の権利チェックで実施する。
  - アプリ内表示名と App Store Connect のレコード名（現在 "Pocket Agent Dev"）への反映は、製品化の形の判断に合わせて後日行う。今回は何も変更しない。
  - リポジトリ名（pocket-agent-ios）など開発上の呼称は当面そのまま使う。
- 理由: 開発時の仮称（Pocket Agent）のまま製品化の判断を進めると、表示名・ストア情報・権利確認が後からずれる。日本語の正式名称だけを先に確定し、英語表記と表示への反映は、同名アプリとの混同リスクと製品化の形が固まってから決める。
- 影響要件: なし（名称の決定のみ）
- 状態: 採用

## ADR-046 CER の採点に数字表記の正規化を入れる（物差しの定義変更・系列分離）
- 決定:
  - 採点の正規化（NFKC → 空白・句読点の除去）の最終段に、数字表記の変換を足す。漢数字と算用数字を同一の正規形（単位なしの算用数字の値）へ寄せ、参照文と認識文の両方に同じ変換をかける。変換仕様は `docs/superpowers/specs/2026-11-04-cer-numeral-normalization-design.md`。
  - `tools/cer.py` と Core の `TranscriptionScorer` を同時に変えて同一ルールを保ち、両実装に同じテストケースを流して一致を確かめる。`tools/cer.py` には旧ルールを再現する `--keep-numerals` を足す。アプリ内採点は常時変換する。
  - 変換できない・曖昧な表記（単独の大単位、桁並び読みと単位表記の混在など）は変換しない。
- 理由: 初回ベースラインの A（20.55%）の大半は数字の表記ゆれで、数字の多い文ほど CER が実態より悪く出る。精度改善の効果測定が表記に引っ張られないよう、CER が認識そのものを測る形にする（ベースライン文書の未決課題への回答）。
- 系列の扱い: 変更後の採点は新系列とし、旧系列の値は消さずに並記する。初回ベースラインの認識テキストを新ルールで再採点した参考値は A 2.44% / B 0.00% / C 8.64%（旧系列は A 20.55% / B 2.63% / C 9.88%）。アプリ内ログ行の `ref=` / `hyp=` 文字数も正規化で変わる（例: A の ref は 73 → 82）。合成音声系列（`src=synth`）と実声系列の区別は従来どおり。
- 検証: Core `TranscriptionScorerTests`（`TranscriptionScorerNumeralTests`）と `tools/test_cer.py` で同一ケースを確認。RED: run 41768864576（Core package tests のみ失敗）。GREEN: run 41778190124（PR #9、全ステップ成功）。途中の run 41769393341 ではアプリ側 `TranscriptionCheckTests` のログ行の文字数が旧ルールのままだったため単体テストが失敗し、期待値を新系列（A の ref 73→82、B の ref 76→77）に直してから全グリーンになった。
- 影響要件: なし（検証の採点ルールのみ。認識そのものは変わらない）
- 状態: 採用

## ADR-047 専門用語対策は代替候補の選び直し→用語辞書の順で実験する
- 決定:
  - 固定文 C の専門用語エラー（新系列 CER 8.64%、用語エラー数 4）への対策として、まず `SpeechTranscriber` の代替候補（reportingOptions へ `.alternativeTranscriptions` を追加）を用語リストで選び直す実験（実験 1）を行い、届かない範囲を用語辞書の後処理（実験 2）で補う。判断基準は設計書 `docs/superpowers/specs/2026-11-04-term-accuracy-design.md` の数値どおりとする。
  - 実験 1 の実装: 用語リストと選び直しの純ロジックは Core に置く（`TranscriptionTerms` / `AlternativeSelector`。採用条件は「用語出現数が元の text より多い候補の中で編集距離最小、同点なら元のまま」）。オプションの合成は共有ビルダー `ProgressiveTranscriber`（`.progressiveTranscription` プリセットのオプション集合に `.alternativeTranscriptions` を union し、フルイニシャライザで組み立てる）が担う。自動チェックに実験 ON/OFF スイッチを置き、同一音源で両条件を比較する。測定ログには両条件の `cer.journal` 行（ON は末尾に `alt=on termerrors=<n>` を追加）を残し、本文は残さない（ADR-026）。
  - 実験 2 の実装: 補正の純ロジックは Core に置く（`TermCorrector`）。ペアは無条件 2 件（路行装置→露光装置、ぶどまり→歩留まり）と文脈条件つき 2 件。企画→規格 は直後が を超え / が超え / 外 / 値 のときだけ（規格の用法＝限度超過・規格外・規格値に限る条件で、「企画＝計画」の通常用法には触れない）、先幅→線幅 は直後が測定系の連語（のばらつき等）のときだけ発動する。ペア単位の ON/OFF（`disabledRuleIDs`）を持ち、補正は final テキストにだけ適用する。自動チェックに実験 2 スイッチを置き、実験 1 の選び直しの上に重ねて ON/OFF を比較する。測定ログの ON 行は末尾に `dict=on termerrors=<n> corrections=<n>` を足し、発動件数のみ残す（ADR-026、形式はベースライン文書で定義）。
  - 採用が決まるまでライブ経路（日誌）の確定テキストと標準設定は変えない。標準設定は従来どおり `.progressiveTranscription` プリセットで、自動チェックと同一に保つ（ADR-044）。実験スイッチが唯一の意図的な乖離で、検証画面に明示する。
- 理由: 主経路の `SpeechTranscriber` には用語ヒント（contextual strings）の公式手段が無く、エンジンが出す情報の範囲で改善するしかない。代替候補はエンジン自身の再解釈であり、決め打ち補正より過剰補正の危険が小さい。
- 検証: Core `TranscriptionTermsTests` / `AlternativeSelectorTests`、App `ProgressiveTranscriberTests`（プリセット構成の裏取りを兼ねる。`.progressiveTranscription` は reportingOptions が volatileResults + fastResults、attributeOptions に audioTimeRange を含まないことを CI で確認）/ `TranscriptionExperimentTests`。RED: run 41840522226（Core package tests のみ失敗）。実装初回は合成オプションの型注釈を 2 度誤りシミュレータビルドで失敗（run 41842185686、41844203003）。Apple DocC の宣言で `Set<SpeechTranscriber.ReportingOption>` が正しい形と確定させて修正。GREEN: run 41847684876（PR #10、全ステップ成功）。
- 実験 1 の実機測定（2026-11-05、iPhone 15、TestFlight build（main 5216912 / Codemagic build 6aebb41a）、計画 Task 4）: A は CER ON 2.44% / OFF 2.44%・用語エラー 0→0・候補ヒット 0、B は 0.00% / 0.00%・0→0・0、C は 8.64% / 8.64%・4→4・0。代替候補に対象用語が 1 件も含まれておらず「不発」。設計書の判断基準どおり**実験 1 は不採用**とし、ライブ経路への組み込み（計画 Task 5）は行わない。記録はベースライン文書の「実験1の測定」と計画書 Task 4。
- 実験 2 の検証: Core `TermCorrectorTests`（C の実測誤文 4 件の補正、A・B で発動ゼロ、「企画」の通常用法で発動しないこと、ペア単位 OFF）、App `TranscriptionExperimentTests` の辞書ケース。RED: run 41931972086（PR #11、Core テストのみ先行）。GREEN: run 41932238853（PR #11、全ステップ成功）。実機での ON/OFF 測定と採用判定は計画 Task 7（下記の follow-up で完了）。
- 実験 2 の実機測定と採用判定（2026-11-05、iPhone 15、TestFlight build #24（main 891601d、Codemagic build 6aec8758ab17f8deb7530e97）、計画 Task 7）: A は CER OFF 2.44% / ON 2.44%・用語エラー 0 → 0・辞書発動 0、B は 0.00% / 0.00%・0 → 0・発動 0、C は CER ON 0.00% で、補正後テキストの写しから 4 件の誤り（路行装置・ぶどまり・先幅・企画）がすべて直っていることを確認した（用語エラー 4 → 0。C の OFF 側数値と発動件数は今回の画面に写っておらず未記録。辞書なしの同条件の参照値は実験 1 測定の C 8.64%）。採用基準（用語エラー 4 → 1 以下、C の CER 5% 以下、A・B で発動ゼロ）をすべて満たし、**実験 2 は採用**。
- 本採用（follow-up、2026-11-05、PR #12）: 単言語ライブ経路の確定テキストへ `TermCorrector` を常時適用する（`SpeechCapture.correctFinalText` を確定結果ごとに適用し、volatile は素通し。発動件数は件数のみを保持し本文は残さない — ADR-026）。二言語経路は確定処理を単言語と共有しない（`MeetingSession` 内の `LanguageArbiter` 経由）ため対象外のままとし、相互作用は別途設計とする。検証画面の自動チェックは辞書スイッチで OFF（生の認識＝物差しの系列）/ ON（実経路と同一）を引き続き比較でき、既定は ON に変更した（ジャーナル形式は不変）。上記「採用が決まるまでライブ経路は変えない」はこの follow-up で役目を終えた。検証: App `LiveTermCorrectionTests`（実経路の適用点: C 相当の誤文の補正、A・B と「企画を立てる」等の正当な文脈で無変更）。RED: run 42049556248（一時 PR #13 で再確認。PR #12 の初回 run 42042582698 は concurrency で単体テスト前にキャンセル）。GREEN: run 42044719928（PR #12、全ステップ成功）。ベースライン文書の公式値は辞書 ON（A 2.44% / B 0.00% / C 0.00%）へ更新し、辞書なしの値は履歴として残した。
- 影響要件: なし（保存方針は ADR-026 のまま。本採用により単言語ライブ経路の確定テキストは辞書補正後のものになる）
- 状態: 採用（実験 1 は実機測定で不発のため不採用。実験 2 は実機測定で採用基準をすべて満たし、本採用として単言語ライブ経路へ組み込み済み。二言語経路は対象外のまま）

## ADR-048 用語辞書を二言語経路にも適用する（適用点は言語判定の後）
- 決定:
  - ADR-047 で本採用した用語辞書（`TermCorrector`）を、二言語経路の確定テキストにも常時適用する。適用点は `MeetingSession.accept(_:)` のセグメント生成時点とし、受理された候補のうち言語が `ja` のものだけを `SpeechCapture.correctFinalText`（単言語経路と同じ入口）で補正する。
  - 言語判定（`LanguageArbiter`）は常に生の認識テキストで行う。補正は判定の後なので、判定の入力（信頼度の文字数重み付け・`ScriptGuess`）も挙動も変わらない。判定で却下された候補は表示・保存されないため補正しない。
  - 英語・中国語など日本語以外のレーンは補正しない（辞書は日本語認識の誤りを直すもので、中国語レーンには同じ漢字列が正当に出うる）。`laneVolatile`（暫定表示）は単言語経路と同様に素通しし、final のみに適用する。
  - 検証画面の二言語ゲート（段階 A）は認識器と判定器の生の挙動を測る物差しのため、対象外のままにする。適用は実経路（二言語会議）だけ。
  - 発動件数は二言語経路では保持しない。単言語経路の `SpeechCapture.termCorrectionCount` には検証画面の 30 秒テストのログ行という読み手があるが、会議経路には対応する表示・ログが無いため、読み手ができたら一緒に足す。
- 理由: 二言語経路は確定処理を単言語経路と共有せず（`SpeechCapture.report` → `.candidate` → `LanguageArbiter` → `MeetingSession`）、PR #12 の本採用では「相互作用は別途設計」として対象外だった。受理セグメントの生成点は、表示・保存・翻訳・要点入力の全ての下流が共有する単一の確定点であり、ここで補正すれば翻訳ソースまで一貫して補正済みになる。設計は `docs/superpowers/specs/2026-11-09-bilingual-term-dictionary-design.md`、計画は `docs/superpowers/plans/2026-11-09-bilingual-term-dictionary.md`。
- 検証: App `BilingualTermCorrectionTests`（受理された日本語候補の C 相当誤文の補正、翻訳入力が補正済みであること、英語レーン・中国語レーン・正当な「企画」・却下された候補・暫定表示が無変更）。RED: run 42550884632（一時 PR #14、285 テスト中 `BilingualTermCorrectionTests` の 2 テスト・3 issue のみ失敗、他は全通過）。GREEN: run 42550895990（PR #15、全ステップ成功）。なお初回の RED / GREEN 実行（run 42546628244 / 42548741522）は、ランナーイメージの更新で増えたランタイム名（`iPhone19` を含むキー）を `ci/pick-simulator.sh` がバージョン番号として解釈できず、単体テストのステップがテスト実行前に落ちたため無効だった。同スクリプトの堅牢化（数値として解釈できないキーは順序付けから外す）を本 PR の別コミットで直し、そのうえで RED / GREEN を取り直した。実認識の確認は実機のみ（チェックリストの実機確認項目）。
- 影響要件: なし（ADR-047 と同じく保存方針は ADR-026 のまま。本適用により二言語会議の日本語セグメントも辞書補正後のテキストになる）
- 状態: 採用

## ADR-049 検証文の実験系列 E を追加し、辞書変更前に凍結する
- 決定:
  - 固定文 A〜C の物差し（`TranscriptionCheckPassage`）は変更しない。別枠の実験系列 E（Core の `ExperimentPassage`、E1〜E5）を追加する。根拠は `docs/improvement-analysis-2026-11-09.md` の候補 2: 用語辞書の 4 ペアは固定文 C の誤りそのものから作られており、同じ C の 0.00% は汎化の証拠にならない。
  - 構成: E1・E2 は対象 4 語（露光装置・歩留まり・線幅・規格）を C とは別の文脈で使う未見の文で、漢数字を含み数字正規化（ADR-046）も同時に試す。E3 は罠の文（辞書の誤り語を正当な意味で使う文）で、合格条件は辞書発動 0。E4 は用語を含まない約 300 字の日常文（CER の分解能を上げる）。E5 は人名・地名・カタカナ語が多い文。全文はベースライン文書（`docs/verification/2026-11-03-transcription-accuracy-baseline.md`）の実験系列 E の節に記録する。
  - 凍結ルール: E 系列は辞書変更前に凍結し、以後の辞書変更で E の文面は変えない。辞書変更後は、E での発動件数と CER を見るだけにする。「答えを見てから文を作る」形の再発を防ぐためで、文の差し替えが必要になった場合は新しい系列として追加し、E は履歴として残す。
  - 音声は ADR-044 と同じ手順（VOICEVOX ずんだもん ノーマル、speedScale 1.0 で合成し 16kHz mono に変換、base64 同梱 `passage-e1`〜`passage-e5`）。自動チェックとは別のボタンで実行する。ログ行は `cer.journal passage=E1 … src=synth` の形で A〜C の系列と混ぜず、辞書 ON 行の形式は A〜C と同じ（`dict=on termerrors=<n> corrections=<n>` 付き）。
  - E3 の文面の扱い: 検討書が罠の例に挙げた「前回の企画を超える反響」「企画外の出し物」は、現行の spec ルールの発動条件（直後が「を超え」「外」）にそのまま一致し、実際に発動することを実装時に確認した。発動 0 を合格条件とする凍結文には入れず、発動条件の近くを通るが発動しない文（企画を出す／企画書／企画会議／企画の価値、「を超える」が企画の直後でない配置）で E3 を構成した。発動する 2 文型は過剰補正の既知候補としてここに記録し、次の辞書改訂（spec ルールの条件の見直し）で扱う。
- 理由: 辞書が増えるほど（ユーザー辞書などの後続候補を含む）、過剰補正を検知する物差しが先に要る。E 系列は既存の自動チェック基盤の延長で作れ、合成音声の手順（ADR-044）も確立済みだった。
- 検証: Core `ExperimentPassageTests`（参照文の存在、E1・E2 の対象 4 語と漢数字、E3 に `TermCorrector` を適用しても発動 0・無変更、E4 の長さと用語不在、E5 のカタカナ量）、App `ExperimentCheckTests`（ジャーナル行の形式、E1 の誤認識文が辞書で完全復元されること、E3〜E5 で発動 0）、`TranscriptionAutoCheckTests` の E 系列の音声テスト（同梱・16kHz mono・長さ）。RED: run 42623361004（PR #16、Core package tests が失敗）。GREEN: run 42623836521（PR #16、全ステップ成功）。実認識の確認は実機のみ（チェックリストの実機確認項目）。
- 影響要件: なし（測定の物差しの追加であり、保存方針は ADR-026 のまま）
- 状態: 採用

## ADR-050 翻訳エンジンを選択式にし、PLaMo 3 Translate を第 2 エンジンとして追加する（推論ランタイムは未統合）
- 決定:
  - 二言語会議の翻訳エンジンを選択式にする（設定の「翻訳エンジン」節。Core の `TranslationEngineChoice`、UserDefaults キー `translation.engine`、既定は Apple Translation）。第 2 エンジンとして PFN の PLaMo 3 Translate 0.8B（`pfnet/plamo-3-translate-0.8b-GGUF` の `plamo-3-translate-0.8b-Q4_K_M.gguf`、revision `1cf96ae02133958a20074bfdfab76517bb737d00`、573,126,848 バイト）を追加する。
  - 今回の実装範囲はプロトコル境界まで: 選択 UI・切替、GGUF のダウンロード状態管理（`PlamoModelStore`。容量 1.5 倍・モバイル通信の確認・1 本ずつ・中断／削除の意味論は `MLXModelStore` と同じ）、PFML3 プロンプト構築（Core の `PlamoPrompt`）、比較画面（検証画面の「翻訳テスト」で同じ 6 文を Apple と PLaMo の両方で訳す）。実推論は `PlamoInferenceEngine` プロトコルの奥に置き、既定実装 `UnavailablePlamoEngine` は常に「ランタイム未統合」エラーを返す。
  - エンジンの解決は Core の `TranslationEngineResolver` が行い、選んだエンジンが使えないときに他方へ黙って切り替えない。`PlamoRuntimeAvailability.isAvailable = false` の間は、PLaMo を選ぶと `plamoRuntimeUnavailable` となり、会議は翻訳なしで進む（従来の「翻訳データ未導入なら翻訳なし」と同じ扱い）。会議画面と設定のフッターにその旨を明示する。
- ランタイム選定の検討:
  - MLX: PFN 公式の MLX-4bit 重みは `model_type=plamo3` のカスタムアーキテクチャで、config は `architectures=[Plamo3ForCausalLM]`・custom_code。採用中の mlx-swift-lm 3.32.3 の `LLMTypeRegistry`（52 種）に plamo 系の登録が無く、リポジトリ内のコード検索でも plamo の実装が無いことを確認し、棄却。
  - GGUF + llama.cpp: VM 上の llama.cpp b12224 で GGUF Q4_K_M の実動作は検証済み。ただし公式最新リリース v0.9.0 の資産は `nightly-tag.txt` のみで iOS XCFramework が無く、サードパーティ製 SPM ラッパー（pgorzelany/swift-llama-cpp 等）は上流がシミュレータスライスの同梱をやめたため、CI のシミュレータ単体テストと両立せず見送り。
  - 残る選択肢: (a) llama.cpp を CI でソースから XCFramework ビルドする、(b) mlx-swift-lm へ plamo3 を移植する、(c) ラッパーのシミュレータ対応を待つ。ダウンロード済みの GGUF は (a)(c) でそのまま使える。
- プロンプト形式: PFML3（GGUF の chat_template と同じ）。`<|plamo:tag|>dataset<|plamo:msg|>translation<|plamo:tag|>input<|plamo:key|>lang<|plamo:val|>{src}<|plamo:msg|>{text}<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>{tgt}<|plamo:msg|>`。BOS はトークナイザが付けるため文字列に含めない。言語コードは小文字に正規化し `^[a-z]{2,3}(-[a-z]{4})?$` のみ受け付ける。停止マーカーは `<|plamo:tag|>` と `<|plamo:bos|>` で、出力は最初のマーカーで切って前後の空白を除く。原文が空白のみ、または `<|plamo:` を含む文は無効（テンプレートが拒否するため、エンジンへ渡さず `invalidInput`）。原文の前後空白はそのまま渡す。
- メモリ注意: ランタイム統合時は、PLaMo を文字起こし・要点モデルと同時常駐させない。翻訳は文単位の短命処理なので「ロード→生成→解放」を基本とし、会議中は要点モデルとの同時ロードを避ける設計にする。
- 用語集: PFML3 は glossary 記法を持つが、今回は使わない（将来拡張。ADR-047 / ADR-048 の用語辞書との関係は統合時に設計する）。
- ライセンス: PLaMo Community License。個人・非商用の利用は無償・事前登録不要、商用利用は事前登録が必要なため、M5 の権利確認リストへ追加した。ダウンロード確認ダイアログにライセンス名・サイズ（約 573 MB）・通信の発生（モバイル通信時は Wi-Fi 推奨）を表示する。
- 検証: Core `TranslationEngineTests`（`TranslationEngineChoiceTests` / `PlamoPromptTests` / `TranslationEngineResolverTests`: 表示名・保存キー・rawValue の往復、日→英プロンプトの完全一致、言語コードの小文字化、空文字・空白のみ・`<|plamo:` 混入・不正な言語コードで nil、原文の前後空白の保持、停止マーカーでの切り取りと trim、Resolver の全分岐）、App `PlamoTranslatorTests`（プロンプトの受け渡し、停止マーカー以降の除去、`invalidInput` ではエンジンを呼ばないこと、既定エンジンで `runtimeUnavailable`）、App `PlamoModelStoreTests`（容量不足の拒否、モバイル通信の確認要求、成功→ダウンロード済み、失敗文、中断→未ダウンロード、削除、ディレクトリ配置、`HubPlamoDownloader.isDownloaded` のサイズ一致判定、シミュレータでのダウンロード拒否）。RED: run 42639294651（PR #17、テストのみのコミットで Core package tests のみ失敗）。GREEN: run 42640794803（PR #17、全ステップ成功）。実機での切替・ダウンロード・比較画面は未確認（チェックリストの実機確認項目）。
- 影響要件: FR-15
- 状態: 採用（実機未検証、ランタイム未統合）

## ADR-051 PLaMo 3 Translate の推論ランタイムとして llama.cpp を XCFramework 化して統合する
- 決定:
  - ADR-050 の残りの選択肢 (a) を採用する。llama.cpp **b12224**（VM で GGUF Q4_K_M の実動作を検証済みの系統。タグは `ci/build-llama-xcframework.sh` にピン留め）を、上流の `build-xcframework.sh ios-device ios-sim` で XCFramework 化し、`Vendor/llama.xcframework` としてアプリにリンクする（動的フレームワークなので embed する）。
  - バイナリはリポジトリにコミットしない。CI（GitHub Actions）は「llama.cpp のバージョン＋ビルドスクリプトのハッシュ」をキーにキャッシュし、Codemagic も同じスクリプトとキャッシュパスで揃える。生成は冪等で、スタンプファイル（`Vendor/.llama-xcframework-version`）が一致すれば再ビルドしない。GitHub Actions のタイムアウトは初回ビルドを見込んで 60 分に延ばした。
  - `PlamoInferenceEngine` の実実装 `LlamaCppPlamoEngine` を追加し、`PlamoTranslator` の既定エンジンにする。`PlamoRuntimeAvailability.isAvailable = true` に反転し、会議・比較画面はそのまま一貫して有効化される。`UnavailablePlamoEngine` と `PlamoTranslatorError.runtimeUnavailable` は廃止し、エラーは `modelNotDownloaded`（ファイルなし）と `inferenceFailed`（ロード／生成の失敗）に分ける。Core の `plamoRuntimeUnavailable` の文言は「利用できません」に更新した（resolve の分岐は残すが、実運用では到達しない）。
  - 生成は 1 呼び出しごとに「ロード→生成→解放」を完結させる（ADR-050 のメモリ規律）。llama のオブジェクトはスレッド安全でないため、エンジン内の serial queue で直列化する。実機では Metal に全レイヤーをオフロードし（`n_gpu_layers = 99`）、シミュレータでは CPU のままにする。
- サンプリング: greedy（temperature 0）。VM の llama-server 検証（`translate.py`）と同じ構成で、訳文の再現性と安定性を優先する。最大生成は 1024 トークン（同検証と同じ）。コンテキストは 2048 で、生成上限は「2048 − プロンプトのトークン数」との小さい方にする（窓を超えて decode が失敗するのを避ける）。停止は EOG と PFML3 の停止マーカー（`<|plamo:tag|>` / `<|plamo:bos|>` を特殊トークンとしてトークナイズした ID）で判定し、テキスト側の切り取り（`PlamoPrompt.cleanedOutput`）と二重に効かせる。
- 検証範囲の線引き: CI では両スライスのコンパイル／リンク成立と、モデルファイルなし／破損ファイルでのエラー表面化を保証する。573 MB の GGUF を CI で落として実推論はしない。実モデルでの推論は、ファイルが存在する場合だけ走る統合テスト（実機・手元用。CI では素通り）を用意した。モデル＋プロンプト自体の正しさは VM の llama.cpp 実績（英日・日英・日中を確認済み）が基準で、iOS 側の出力の一致は実機未検証。
- 用語集: 引き続きスコープ外（ADR-050 の将来拡張のまま）。
- 検証: Core `TranslationEngineTests`（`plamoRuntimeUnavailable` の文言更新）、App `PlamoTranslatorTests`（既定エンジンが未ダウンロードで `modelNotDownloaded`、`isAvailable = true`、エラーメッセージ）、App `LlamaCppPlamoEngineTests`（未ダウンロード／破損ファイルのエラー、既定 URL がストア配置と一致、実モデルがある場合のみ翻訳スモーク）。RED: run 42833220901（PR #18、テストのみのコミットで Core package tests が失敗）。実装コミットの run 42837072384 では Core / Runtime テスト・プロジェクト生成・依存解決まで成功し、Build（iOS Simulator）で `Vendor/llama.xcframework` 不在のため失敗した。これは ios-ci.yml へのビルドステップ追加が未反映のためで、原因は Muse GitHub App に Workflows 権限がなく、API（Git Data / Contents の両方）経由で workflow ファイルを変更できないこと（403 Resource not accessible by integration）。ビルドスクリプトとキャッシュ設計は本 PR に含まれており、権限付与後に ios-ci.yml の 1 コミットで反映でき、その run で GREEN を確定してここに記録する。
- 検証の追記（2026-11-11）: ios-ci.yml の変更は所有者が Web UI から直接コミット（969957b）して反映した。その後の run 42919232997（head f252172）で残った失敗は1件のみで、`LlamaCppPlamoEngine.swift:25` の MainActor 分離エラー（非分離の `defaultModelURL()` が @MainActor クラス `MLXModelStore` の `static var baseDirectory` を参照）。修正として `MLXModelStore.baseDirectory` を `nonisolated` 化した（d5f6d56）。同プロパティは `URL.applicationSupportDirectory` からの純粋な導出のみで actor 状態に一切触れないため、これが最小で安全な直し方である。**GREEN: run 42922352418**（head d5f6d56）が全ステップ成功 — llama.xcframework ビルド、Core / Runtime パッケージテスト、シミュレータ／実機向けビルド、シミュレータ単体テストを含む。これで PR #18 の CI はグリーン確定。
- 影響要件: FR-15
- 状態: 採用（実機未検証）

## ADR-052 Hub ダウンロードを downloadSnapshot から個別ファイル取得へ切り替える
- 背景（実機障害 2026-11-11）: TestFlight ビルド 30 で PLaMo モデルのダウンロードが 100% に達した直後に失敗表示となった。原因は swift-huggingface 0.13.0 の `downloadSnapshot` の実装にある: 宛先へのダウンロードと進捗 100% の通知が完了した後、末尾で `guard let cache else { throw HubCacheError.snapshotRequiresCacheOrDestination }` に入り、**キャッシュなしのクライアントでは成功しても必ず throw する**（ピン留めリビジョン f0a0cb4 のソースで確認）。両ダウンローダ（`HubPlamoDownloader` / `HubModelDownloader`）とも `HubClient(cache: nil)` でスナップショットを使っていたため、ファイルは着地しているのに失敗扱いになっていた。アプリ再起動後の `refresh()` で「ダウンロード済み」に転ぶのもこの帰結。
- 副次的な欠陥: PLaMo の glob `*.gguf` はリポジトリ内の全量子化 4 ファイル（Q2_K / Q3_K_M / Q4_0 / Q4_K_M、計 2,017,194,752 バイト ≒ 2.02 GB）にマッチし、必要な Q4_K_M（573,126,848 バイト）の約 3.5 倍を落としていた。容量チェックと表示文は 573 MB 前提のため不整合だった。
- 決定:
  - PLaMo: スナップショットを廃し、ピン留めした 1 ファイルを `HubClient.downloadFile` で最終配置へ直接落とす（`downloadFile` はキャッシュなしでも動作する）。開始前に `prepareForDownload` でディレクトリを整える: 他量子化の GGUF は削除し、サイズ一致の既存ファイルがあれば再ダウンロードせず再利用する（上記の障害で着地済みの端末を救済する）、サイズ不一致のファイルは削除する。
  - MLX: スナップショットを廃し、`listFiles` で列挙 → 従来 glob と同一の fnmatch 意味論（flags 0）で選択（`selectFiles`）→ `downloadFile` で個別に落とす。進捗は実サイズ（LFS は `effectiveSize`）を重みとする集約 Progress で報告する。
  - キャッシュを使う案（スナップショットの正規経路）は、モデル本体と同量の二重保管になるため採らない（ADR-050 の「キャッシュなし」方針は維持する。変わるのは取得 API のみ）。
- 検証: App `PlamoModelStoreTests` に `prepareForDownload` の 3 件（完全な既存ファイルの保持と残骸 GGUF の削除・不完全ファイルの削除・未着地では未完了）、App `MLXModelStoreTests` に `selectFiles` の 2 件（対象拡張子のみ保持・ネストしたパスへの fnmatch 到達）を追加。ネットワーク自体は従来どおり実機検証（チェックリストの PLaMo / MLX のダウンロード項目）。
- 影響要件: FR-15、モデル管理全般
- 状態: 採用（実機での再ダウンロード確認待ち）

## ADR-053 要求の正を要件基準文書へ入れ、金庫を機構化する
- 背景: `docs/gap-analysis-2026-11-16.md` の分析で、最大の構造原因は「要求の正が開発者の読む文書に入っていない」ことだった。存在理由の再定義（2026-11-03、金庫）と舵（文字起こしへの集中）、エージェントの位置づけ（金庫の中で働く執事）、測定の制約（実機確認は所有者 1 人に直列で依存し、宿題を際限なく積まない）は、要件基準文書 `AGENT_REQUIREMENTS.md` と `CLAUDE.md` のどこにも書かれていなかった。あわせて金庫は「経路ごとの約束」で守られており、ADR-026（ログに本文を入れない）と実装の食い違い、本体データ（SwiftData ストア）だけバックアップ除外が無いこと、アプリ全体の通信を検査する仕組みが無いことが判明した。
- 決定:
  - `AGENT_REQUIREMENTS.md` を版 1.1 とし、第0章に存在理由（金庫）、改善の舵（文字起こし）、エージェントの位置づけ、測定の制約を追記した。第0章と第1章以降が食い違うときは第0章を優先する。対象 OS（iOS 27）とアプリ名（ポケット執事）も現行に合わせ、`CLAUDE.md` のゴールも同じ内容に書き換えた。
  - 文書のズレを注記で直した: ADR-001・004・006・007 の状態欄「CI 未実行」は起票時点の記述であること、ADR-011 は所有者が Claude 経路を使わない間は暫定のまま凍結すること、ADR-018 は `AGENTS.md` の現行運用（RED を main に push しない）に置き換えられたこと、ADR-042 のメモリ数値（2972 MB は測定 1 の値、測定 2 は 2066 MB）を訂正したこと。
  - 測定ログから本文を外した（推奨 2(a)）: 音声 30 秒テストの確定テキスト全文、要約テストの本文、二言語ゲートの発話テキストをログに書くのをやめ、字数・件数だけにした（`MeasurementLogLines` に整形を分離）。以前のビルドが書いた本文行は、読み込み時に取り除く。ADR-026 の文言に実装を合わせた。
  - SwiftData ストアにバックアップ除外とファイル保護を付けた（推奨 2(b)）: `StoreFileGuard` がストア本体と SQLite の -wal / -shm に `isExcludedFromBackup` と `completeUnlessOpen`（ロック中の会議録音でも開いているハンドルで書き続けられるため `complete` ではない）を起動ごとに付ける。
  - 通信検査テストを足した（推奨 2(c)）: `NetworkIsolationTests` が `URLProtocol` の差し替えで `URLSession.shared` 経由のリクエストを捕捉し、端末内モデル選択時に記録・会議・チャットの経路から通信要求が出ないことを確かめる。到達範囲は `URLSession.shared` を使う自前コード（`ClaudeAdapter`、`MeasurementUploader`）まで。独自セッション（swift-huggingface の `HubClient`）、URLSession より下のソケット（llama.cpp、MLX）、Apple フレームワークの別プロセスでの動作は、このテストでは未確認のままである。
  - Claude を選んだときに日誌・会議を送る経路（ADR-040）の扱いは、推奨 2(d) の案 A/B/C として所有者に諮り、2026-11-17 に案 C（現状維持）が決まった。Claude を選んだときは日誌・会議の文字起こしを送り（ADR-040 のまま、チャット画面の送信内容の注意書きも現行どおり）、金庫の説明は「既定では外へ送らない」に留める（要件文書 第0章 0.1 の決定事項）。
- 検証: App テストに `MeasurementLogLinesTests` 6 件（本文がログに残らず字数・件数が記録されること、旧形式の本文行が読み込み時に除かれること）、`StoreFileGuardTests` 5 件（対象ファイルの列挙と除外・保護属性）、`NetworkIsolationTests` 3 件（端末内経路で捕捉リクエスト 0 件）を追加。CI の結果は PR で確認する。
- 影響要件: AGENT_REQUIREMENTS 版 1.1 第0章、FR 全般（金庫の不変条件）
- 状態: 採用
  - 注記（2026-12-05、ADR-054）: 起票時は「CI 検証待ち」だった。CI は run 43893587040 が全ステップ成功（グリーン）し、PR #20 は a527eb5 でマージ済みである。この状態欄の stale の指摘は擬似佐事レビュー（シボ、2026-11-22）の気づきによるもので、本注記の追記がその対応になる。

## ADR-054 ストリーミング MoE（Qwen3.6-35B-A3B）の検討・スパイクを要件 0.2 / 0.3 の例外として記録する
- 背景: 2026-12-04 の X 投稿（@AILogDev）で、Qwen3.6-35B-A3B が iPhone 単体で動作する様子が示された。所有者はこれを見て 2026-12-05 に「ポケット執事への組み込みを検討して」と指示し、検討書（`docs/moe-streaming-study-2026-12-05.md`）の推奨（D: 段階導入 × B: phone-store 方式）に対して同日に「進めよう」と承認した。
- 決定:
  - 本件を、要件第0章 0.2（改善の舵は文字起こし。文字起こしにも金庫にも直接は効かない機能は足さない）と 0.3（端末内エージェントを賢くする投資は舵より後）に対する、所有者指示による例外として記録する。検討書 5 章のとおり、35B MoE の組み込みは「賢くする投資」そのものであり、通常の優先順位の外にある。
  - 例外の範囲は、検討書の作成（済み）と、実機不要のスパイク S1〜S3（検討書 8 章）までとする。D（段階導入）の実装着手は、本 ADR の範囲外であり、別途の所有者判断が必要である。
  - 舵（文字起こし改善）の作業は本件のために止めない・後回しにしない。
  - 設計制約として記録する: 将来の実装仕様では、録音・文字起こし中は大物モード（35B）を起動しない排他を入れる。6GB 機で 35B ランタイムと SpeechAnalyzer を重ねて Jetsam に落とされた場合、失うのは舵である文字起こしの方になるため（検討書 6.5）。
  - 推奨構成は検討書どおり D × B とし、A（Swiftlet）はスパイクの比較対象とする。
  - あわせて、ADR-053 の状態欄に残っていた stale（「CI 検証待ち」のまま）を、本 ADR と同じ変更で直した（CI グリーン run 43893587040、PR #20 マージ済み a527eb5）。これは擬似佐事レビュー（シボ、2026-11-22）の気づき 1 件への対応である。
- 検証: スパイク S1〜S3 の結果は `docs/moe-streaming-spike-results-2026-12-05.md` に記録する。実機での確認は行わない（0.4。新しい宿題にせず、既存の実機確認の束に載せられる時まで保留）。
- 影響要件: AGENT_REQUIREMENTS 版 1.1 第0章 0.2 / 0.3（例外の明示）
- 状態: 採用（スパイク S1〜S3 を実施中。D の実装は未判断）

## ADR-055 ストリーミング MoE の D（段階導入）の実装を始める（大物モード、D × B）
- 背景:
  - ADR-054 は、ストリーミング MoE（Qwen3.6-35B-A3B）について検討書の作成とスパイク S1〜S3 までを要件 0.2 / 0.3 の例外とし、D（段階導入）の実装着手は別途の所有者判断に留保した。
  - スパイク S1〜S3 は完了した（`docs/moe-streaming-spike-results-2026-12-05.md`）。S1: SwiftletCore は CI で組み込み可（run 47471537654）。dmeng は上流の `Package.swift` が `unsafeFlags` を含むためリモート依存にできず、組み込みは (a) CMake ビルドから XCFramework を作るか、(b) ソースをベンダーするかの二択になる。S2: 20GB 級の DL 基盤の部品（`ManifestModelVerifier`、`HubModelDownloader.streamingGlobs` / `selectFiles(_:globs:)`、`DiskSpaceRule` の 20GB 級スケール確認）が揃い、CI はグリーン（run 47505955289）。S3: dmeng はエンジンと DL を分けられる（エンジンはローカルのモデルディレクトリを受けて開く）。公開 API はトークン単位（`prefill` / `step` / `stepSample` / `sync`）で、チャットテンプレート・トークナイザ・会話管理は含まない。上流アプリは `com.apple.developer.kernel.increased-memory-limit` entitlement を使っている。
  - スパイクの PR #21 は 2026-12-06 に main へマージされた（merge commit 1396724）。
- 決定:
  - 所有者が 2026-12-06 に D の実装開始を決めた。ADR-054 の「D の実装着手は別途の所有者判断が必要」はこの決定で満たされた。本 ADR は ADR-054 の例外（要件 0.2 / 0.3）の範囲を、D の実装まで広げるものである。
  - 構成は D × B とする。既定モデルは現行の小型モデル（Qwen2.5-1.5B、`MLXModelRegistry.default`）のまま変えず、Qwen3.6-35B-A3B は任意ダウンロードの「大物モード」として足す。既定を 35B に替える形は採らない。
  - 土台は B（dmeng / prefetchable-store 方式）とする。A（Swiftlet）は採らない。主対象の iPhone 15 が A の想定下限に届かないためである。スパイクで得た A の知見は、スパイク結果の文書に記録として残す。A を採らないので、S1 で組み込み確認のためだけに足した SwiftletCore 依存（`project.yml` と `App/Package.resolved`）は、実装計画の段階 0 で外す。
  - 設計制約を引き継ぐ: 録音・文字起こし中は大物モードを起動しない（ADR-054）。
  - 大物モードの対象用途は、日誌の要約・整形（テキストを入れてテキストを出す）に限る。チャットとエージェント（ツール呼び出し）は対象外とする。dmeng にはツール呼び出しの口が無く、速度の面でも対話に耐えないためである（検討書 6.3 / 7 章）。
  - 舵（文字起こし改善）の作業は、本件のために止めない・後回しにしない。
  - 設計は `docs/superpowers/specs/2026-12-06-moe-big-mode-design.md`、実装計画は `docs/superpowers/plans/2026-12-06-moe-big-mode.md`。dmeng の組み込みは (a) XCFramework 化（ADR-051 の llama と同型）を採り、`ios-ci.yml` の変更は所有者が GitHub の Web UI で適用する（Muse GitHub App に Workflows 権限が無いため。ADR-051）。
- 検証: 設計書と実装計画の作成をもって着手とする。各段階は CI で検証する（段階の切り方は実装計画）。実機での確認は段階ごとに積まず、既存の実機確認の束に 1 回分としてまとめる（要件 0.4）。
  - 段階 0（Task 0-1、SwiftletCore 依存の撤去）が完了した。PR #23（作業枝 feat/moe-big-mode-stage0）。project.yml から Swiftlet パッケージとターゲット依存を外し、App/Package.resolved から swiftlet / swift-nio / swift-atomics / swift-system の4ピンを外した（ピン17件→13件）。swift-nio / swift-atomics / swift-system が Swiftlet 由来であることは、Swiftlet（ピン留めリビジョン 36085b44）と他の直接依存の Package.swift を実読して確認した（EventSource 1.5.1 の swift-nio 依存は trait 条件付きで、現行の解決ではピンに現れない）。CI は、初回 run 47597824215 が Runtime パッケージテスト（本変更と無関係のステップ）で失敗したが、同一内容の再実行 run 47599143489 で全ステップ成功した。
  - 段階 1 の Task 1-2（RED）と Task 1-3（GREEN）が完了した。PR #24（作業枝 feat/moe-big-mode-stage1）。Task 1-2 は `BigModelStoreTests`（20件）と `MovedStoreManifestTests`（9件）を先に push し、CI run 47602686759 でアプリ単体テストのステップだけが失敗した（RED として設計どおり）。Task 1-3 は `BigModel` / `ModelDownloadGate` / `BigModelStore` / `MovedStoreManifest` を実装し、MLX・PLaMo 両ストアへ gate を接続した。CI run 47620265071 で全ステップ成功（build-and-test、success）。
  - 段階 3a の Task 3a-1（設計書 3a 章への追記）、Task 3a-2（RED）、Task 3a-3（GREEN）が完了した。PR #25（作業枝 feat/moe-big-mode-stage3a）。Task 3a-2 は `BigModeTextClientTests`（8本）と `BigModeRuntimeTests`（7本）を先に push し、CI run 47634686718 でアプリ単体テスト「Unit tests (iOS Simulator)」だけが failure（RED として設計どおり）。Task 3a-3 は `BigModeEngine` / `BigModeTextClient` / `BigModeRuntime` の 3 ファイルを実装し、CI run 47645714287 で全ステップ成功（build-and-test、success）。
  - 段階 2 の Task 2-1 と Task 2-2（設計書 2 章の手順 1）が完了した。PR #28（作業枝 feat/moe-big-mode-stage2）。ピンは jalenluorion/prefetchable-store の `c391baa73a53d4b26df27a213e616c9d029dcf3d`（上流にタグは無く、スパイク S3 が読んだ 2026-12-05 時点の main HEAD で、2026-12-07 時点でも HEAD）。`ci/build-dmeng-xcframework.sh`（新規）と `codemagic.yaml` の変更（キャッシュパスとビルドステップ）を push し、CI run 47833541749 で全ステップ成功した。スクリプトはまだワークフローから呼ばれておらず、実際に走るのは所有者が手順 2 で `ios-ci.yml` の差分を同じ作業枝に適用したときである。CMake の成果物の形（静的ライブラリ 4 本を `libtool` で統合、metallib なし）と `DM_ARCH` の注意点は、設計書 1 章「段階 2 で確定した値（2026-12-07）」に記録した。
  - 段階 2 の Task 2-3〜2-5 が完了し、段階 2 全体が完了した（2026-12-20）。所有者が作業枝 feat/moe-big-mode-stage2 に `ios-ci.yml` の差分を適用し（Task 2-3）、dmeng ビルド初回 run 50584533538 が成功した（ビルド所要 91 秒、修正不要。Task 2-4）。Task 2-5 は計画からの逸脱として、RED → GREEN の 2 回 push をせず、リンク（`project.yml`・`Dmeng.swift`）と `DmengLinkTests` を同時に入れた。失敗は run 50586548498 と run 50589656795 の 2 回で、修正は embed:false 化＋libc++/Metal/Foundation の明示リンク、EXCLUDED_ARCHS への x86_64 追加である。run 50590605405 で全ステップ成功し、PR #28 を main へマージした（merge commit 0fc407ed64369fcb27a656632a5c6a5e6a06c763）。main の CI run 50592988673 も全ステップ success であった。
- 影響要件: AGENT_REQUIREMENTS 版 1.1 第0章 0.2 / 0.3（例外の範囲を D の実装まで広げる）、0.4（実機確認は 1 回分に束ねる）、FR-02 / FR-03（モデル選択と利用可否の表示）、FR-14 / FR-15（端末内モデルのロード・解放、モデル資産管理）
- 状態: 採用（設計中）

## ADR-056 大物モードのエンジン方式は dmeng を維持する（Corvelis は不採用）
- 背景:
  - ADR-055 で大物モードの土台を B（dmeng / prefetchable-store 方式）と決めた。その後、2026-12-06 に @AILogDev が llama.cpp 製の Swift パッケージ Corvelis/Qwen4-iPhone を公開し、段階 2（dmeng の XCFramework 化）に入る前に、所有者の指示で両方式の比較検討を行った（`docs/moe-engine-comparison-2026-12-07.md`）。
  - 比較の推奨は dmeng 維持であり、所有者が 2026-12-07 にその推奨を採択した。本 ADR はその採択を記録する。
- 決定:
  - エンジン方式は dmeng（prefetchable-store を CMake から XCFramework 化する方式）を維持し、ADR-055 の計画どおり段階 2 へ進む。
  - Corvelis/Qwen4-iPhone は不採用とする。理由の要約:
    1. 6GB 機（iPhone 15 系）での動作証拠がない。検証は iPhone 17 Pro（12GB）のみで、著者自身が初版に「12GB の iPhone が要る」というゲートを入れていた。
    2. Corvelis のランタイムは GGUF アーキテクチャ `qwen4exp`（Qwen4-35B-A3B）専用で、ADR-054 / 055 の対象モデル Qwen3.6-35B-A3B が読み込み時に弾かれて動かない。切り替えはエンジン交換ではなく対象モデルの交換を伴う。
    3. ダウンロード容量が増える（phone-small 20.35GB に対して約 29.8GB）。あわせて段階 1 で作った資産と段階 3a のトークン単位プロトコルが Corvelis のメッセージ単位 API では作り直しになり、3b の RED テスト（PR #26）も流用できない。
  - 再検討の条件は比較文書 7 章の 3 件とする:
    1. 段階 2 で、(a) CMake からの XCFramework 化でも、(b) ソースのベンダーでも、device スライスの Metal 構成のビルドが CI で通らなかったとき。
    2. Corvelis のリポジトリ（または第三者）が、6GB 機での動作記録を機種と数値つきで公開したとき。
    3. phone-store / dmeng の上流が、当方のピンを取り直せない形で消えた、またはライセンスを変えたとき。
  - PR #26（段階 3b の RED）はそのまま残し、段階 2 の完了後に 3b として進める。
- 検証: 本 ADR と比較文書は docs のみの変更であり、CI は走らない（AGENTS.md の CI 対象外）。段階 2 以降の実装は各段階で CI により検証する。
- 影響要件: ADR-055 の構成（D × B）を変更しない。AGENT_REQUIREMENTS への影響なし。
- 状態: 採用

## ADR-057 Gemma 4 E2B と Irodori TTS v5 の同時実行を検証画面に追加する
- 背景（2026-12-13）: iPhone 上で端末内の文章生成と音声合成を並行実行できるか、佐事の指示で iPhone 17e と iPhone 15 を対象に調べる。生成速度、読み上げ開始の遅延、合成速度、メモリ余裕を実測する。
- 決定
  - 要件第0章 0.2 / 0.3 に対する所有者指示の例外を、設定の検証画面 1 枚に限定する。本線のチャット、日誌、メモへの接続は本 ADR の対象外とする。既定モデルは Qwen2.5 1.5B を維持する。
  - Gemma 4 E2B のテキスト専用 MLX 4bit と Corvelis IrodoriTTSV5 0.3.1 の INT8 は、画面での明示操作で取得する。両モデルは端末内で実行し、測定ログは数値と固定の項目名だけを残す（ADR-026）。
  - 既存 MLX モデルを解放してから、Gemma が確定した文を順に Irodori へ渡す。音声の合成と再生は文ごとに直列化し、Gemma の生成と並行させる。
- 検証: CI で依存解決、シミュレータ・実機向けビルド、文分割・整形・取得対象の単体テストを確認する。実機確認は佐事の 1 回分の作業に束ね、両端末での結果を [実機検証手順](verification/2026-12-13-gemma-irodori-voice-check.md) に記録する。
- 影響要件: 第0章 0.1（本文を端末内に保持）、0.2 / 0.3（検証画面に限る例外）、0.4（実機確認を束ねる）、FR-14 / FR-15
- 状態: 実装済み、CI成功（run 49103862040、PR #29）、実機未検証

## ADR-058 chibi-tts を音声エンジンとして採用する（条件付き、Irodori は残す）
- 背景:
  - ADR-057 の検証画面は Gemma 4 E2B と Irodori TTS v5 の同時実行を測るもので、Irodori 側はモデル 1.65GB・メモリ約 0.9GiB を占め、iPhone 15 ではメモリ警告が出ている。大物モード（ADR-055、35B）との同居でも音声側の占有が効いてくる。
  - simulacra-inc の chibi-tts / chibi-yomi（Apache-2.0）は、読み決め 6.8MB＋音声合成 3.1MB の合計約 10MB、メモリ約 21MB で端末内完結の日本語音声合成ができる。所有者の指示で iOS 組み込みのスパイクを行い（`docs/chibi-tts-spike-2026-12-20.md`）、結論は「入る（条件付き）」、推奨経路は Rust 静的ライブラリ→XCFramework（dmeng / llama と同型）であった。
  - 所有者が 2026-12-20 に「よくなるならいれよう」と承認した。本 ADR はその承認と条件を記録する。
- 決定:
  - chibi-tts / chibi-yomi を音声エンジンとして採用し、スパイク文書の推奨経路 (a)（`ci/build-chibi-xcframework.sh` で上流をピン留めし、FFI シム＋Swift ラッパ＋前処理移植）で組み込む。`ios-ci.yml` へのキャッシュ復元＋ビルド 2 ステップ追加は所有者が Web UI で適用する（ADR-051 / ADR-055 と同じ制約）。
  - 条件: 実機で速度・メモリ・声の質を確認し、Irodori 比で良くなることが測れるまでは既定の声にしない。まず ADR-057 の検証画面で選べる形に接続し、メモリと RTF を測れるようにする。Irodori は残し、置き換えの確定は実機判定の後に別途決める。
  - モデル約 10MB は、既存の照合つきダウンロード（マニフェスト照合、revision と SHA-256 は上流 catalog のピンを使う）に乗せる。アプリ同梱はしない（声の差し替えと更新をダウンロード側で扱うため）。
  - 要件第0章 0.2 / 0.3 に対する例外の範囲は、ADR-057 の検証画面への接続までとする。本線のチャット・日誌・メモへの接続は実機判定後の別判断とする。
  - M5（販売前権利確認）への追加項目: chibi 一式の帰属表示（NOTICE）と、教師モデル Irodori-TTS の蒸留物への追加条件の有無の確認。
- 検証: 各段階を CI で検証する（iOS ターゲットビルドの実証、リンク確認テスト、前処理移植の照合テスト、合成の単体テスト）。実機確認（速度・メモリ・声の質）は所有者の 1 回分の作業に束ねる（要件 0.4）。
- 影響要件: 第0章 0.1（端末内完結を維持）、0.2 / 0.3（検証画面に限る例外）、0.4、FR-14 / FR-15
- 状態: 採用（2026-12-27 に実機判定の条件を満たし、ADR-066 で既定にした）

## ADR-059 検証画面のモデルダウンロードをファイル単位で再開する

- 背景は、回線切断のたびに Gemma の取得済みファイルまで再取得していたことと、Irodori の失敗表示から再開できることが分からなかったこと。
- Gemma は Hub の一覧にあるサイズとダイジェストの両方が一致する通常ファイルを再利用する。ダイジェストは LFS の SHA-256 または Git blob の OID を使う。照合できないファイルは ADR-052 の個別取得で取り直す。再利用分は進捗に加え、空き容量の判定は残りの取得量に対して行う。取得後の完全性検証に失敗した場合は、再利用したファイルのうち構造検証に失敗したものを削除し、次回の再試行で取り直せるようにする。
- Gemma が使う MLX の Hub ダウンロードでは、低速なモバイル回線で数 GB のファイルを取得できるよう、リクエストの無通信待ちを 3,600 秒、リソース取得全体を 86,400 秒に設定する。
- Irodori は SDK の既存の再開処理を使い、失敗時は取得済みファイルがある場合に再利用できることと Wi-Fi の利用を案内する。
- 検証はアプリ単体テストと [既存の実機確認](verification/2026-12-13-gemma-irodori-voice-check.md) に含める。
- 影響要件は FR-15。CI と実機は未検証。

## ADR-060 Gemma と Irodori の検証は段階実行を既定とする

- 背景は、ADR-057 の検証で Gemma と Irodori が同時常駐し、最初のメモリ警告で即停止していたこと。開始前の可用量判定がなく、停止したフェーズと原因も記録されていなかった。
- 段階実行では生成タスクの終了を待ち、Gemma のコンテナを解放して MLX キャッシュを空にしてから Irodori の合成・再生を開始する。同時常駐を明示選択すると、確定文の合成・再生を生成中に開始できる。終了時はどちらのモードでもモデルを解放する。
- 本線 MLX の進行中のロードをキャンセルし、キャンセル後に成功したロードも含めモデルの解放完了を待ってから、`os_proc_available_memory` の実測値と必要メモリの見積もりを比較する。Gemma のレジストリ容量と Irodori INT8 の表示容量（約 1.46 GiB）をもとに、段階実行は大きい方、同時常駐は合計に 512 MiB の余裕を加える。見積もりを下回ったらロードを開始せず、実測値と見積もりを表示する。
- 検証中は MLX キャッシュ上限を最大 64 MiB に制限し、終了時に元の値に戻す。最初の警告は、実行中の可用量が下限以上であればキャッシュ解放で継続する。2 回目の警告か、開始前チェック通過後に実測値が 128 MiB 未満になった時点で停止する。両条件を同時に満たす場合は可用量の下限割れを記録する。512 MiB と 128 MiB は実機評価に向けた初期値とする。
- 画面とログに測定モード、停止フェーズ・理由コード、警告回数、警告によるキャッシュ解放回数、可用量の最小観測値を残す。測定ログに本文や SDK のエラー文字列は入れない（ADR-026）。
- increased-memory entitlement の採否は所有者判断とする。代表機種でモード別に開始判定と実行中の停止・強制終了を記録し、段階実行でもメモリ制約が再現するか、同時常駐が必要かを判断材料にする（ADR-055 に上流の利用例）。
- 影響要件は FR-14 / FR-15。CI と [実機](verification/2026-12-13-gemma-irodori-voice-check.md) は未検証。

## ADR-061 検証画面の失敗時は安全化したエラー要約を画面に出し、ログにはコードだけを残す

- 背景は、build 33 の段階実行が失敗したとき（2026-12-25）、画面に汎用の文しか出ず、元のエラーがどこにも残らないため原因を調べられなかったこと。
- 失敗時の状態文には、フェーズ、エラーの型名（enum はケース名まで）、`NSError` の domain と code を出す。その下に、フェーズごとの次の一手を 1 行で示す。測定結果欄には「エラー」の行を足し、`NSUnderlyingErrorKey` があれば原因の domain と code も出す。enum の関連値は、本文やパスを含みうるため出さない。
- `LocalizedError` の `errorDescription` は画面の測定結果欄だけに、最大 160 字で出す。パスや URL らしき部分が見つかったら、そこから末尾までを省く。「Application Support」のように空白を含むパスは、終わりを文字列から判定できないため。
- Gemma 生成、Irodori 合成、同時実行の 3 フェーズでは `errorDescription` を出さない。SDK にプロンプトや生成文を渡すので、説明文に本文が引用されうる。SDK の全エラー文言に本文が入らないことは確認できておらず、本文かどうかを文字列から見分ける方法もないため、型名・ケース名・domain・code に留める。
- 測定ログに足すのは `error_type`、`error_domain`、`error_code`、`error_underlying` だけとする。値は英数字と `._-`（`error_underlying` は domain と code の区切りに `/`）に制限し、`errorDescription` はどのフェーズでも入れない（ADR-026）。ADR-060 の「SDK のエラー文字列は入れない」は変わらない。
- 対象はこの検証画面に限る。チャットのエラー表示は `LLMErrorDescriber` 経由のみとする ADR-010 のまま変えない。
- build 33 の失敗原因は特定できていない。この変更は診断表示の改善で、失敗そのものの修正は含まない。
- 検証は `GemmaIrodoriFailureTests`（要約の安全化、ログの項目、表示文）。影響要件は FR-14、第0章 0.1、9.1。CI と [実機](verification/2026-12-13-gemma-irodori-voice-check.md) は未検証。

## ADR-062 Gemma 4 E2B の取得元を、固定中の mlx-swift-lm で読める重みに替える

- 背景は、build 34 の段階実行が Gemma のロードで `UpdateError.keyNotFound`（`MLXNN.UpdateError` 3）になり、止まったこと。
- 原因は、取得元 `jorch/gemma-4-e2b-it-lm-4bit` の重みの配置が、mlx-swift-lm 3.32.3（revision 3b339ad）の Gemma4Model と合わないこと。
  - 重みキーが `language_model.embed_tokens.weight` の形で、`model.` が付いていない。`sanitize` が `language_model.model.` へ付け替えるのは `model.` 接頭辞があったキーだけなので、モデルが要求する `language_model.model.*` が見つからない。
  - `embed_tokens_per_layer` も層ごとに分割されていて、モデルが要求する連結済みの 1 本と合わない。このため、キーの改名だけでは直らない。
  - 同じ取得元から再ダウンロードしても、同じファイルが入るだけで直らない。
- 取得元を `jedisct1/gemma-4-E2B-it-txt-mlx-4bit` に替える。model_type は `gemma4`、量子化は均一 4bit（group_size 64）で、`chat_template.jinja` もある。2026-12-26 に index.json 同士を照合し、重みキー 1,096 件が公式 `mlx-community/gemma-4-e2b-it-4bit` の言語モデル部分のキー集合と完全に一致した。取得対象の合計は 2,636,412,921 バイト。
- revision は `43f47c8d55a31895bbadb6fe90cd9fa2f1873e4f` に固定する。他のモデルは `main` のままだが、この取得元は個人のリポジトリなので、後からの更新で重みやキーの配置が変わらないようにする。
- Gemma の完全性判定に、キーの配置の確認を足す。`model.safetensors.index.json` の `weight_map` に `language_model.model.embed_tokens.weight` があり、旧配置の `language_model.embed_tokens.weight` がないことを条件とする。満たさなければ未取得として扱い、ロードに進ませずダウンロードへ誘導する。index がない単一ファイル構成は、これまでの判定のままとする。
- 旧取得元のディレクトリ（約 2.6 GB）は、検証画面を開いて Gemma の状態を確認するときに削除する。対象は旧 id のディレクトリ 1 つだけ。削除に失敗しても処理は続け、次の状態確認でもう一度試す。
- 旧取得元のファイルは使えないので、この変更が入ったビルドでは Gemma の再ダウンロードが 1 回必要になる。取得先は Hugging Face のままで、端末外へ出る経路は増えない。
- 検証は `MLXModelStoreTests`（id と revision、キーの配置の判定、旧ディレクトリの削除範囲）。影響要件は FR-14 / FR-15。CI と [実機](verification/2026-12-13-gemma-irodori-voice-check.md) は未検証。

## ADR-063 モデルの取得中は自動ロックを抑止し、中断後は再開を案内する

- 背景は、Gemma や Irodori の取得中に画面が消えると、アプリに戻ったときに失敗と表示されていたこと。
- MLX と Irodori の取得処理で共通の保持数を管理する。最初の取得で画面の自動ロックを抑止し、iOS のバックグラウンド実行猶予を要求する。猶予の期限切れではバックグラウンドタスクを終了し、最後の取得処理の終了時に自動ロックを戻す。
- バックグラウンド用の URLSession は採用しない。HubClient に注入したセッションでバックグラウンド構成が動くか未検証で、取得結果を受け取るにはデリゲートによる完了処理が必要になる。Irodori は SDK の取得処理を使っており、内部のセッションや完了処理はアプリから制御できない。
- 一時的な通信切断やシステムによるキャンセルは、再開可能な中断として表示する。「再開」は既存の取得処理を呼び出し、Gemma と Irodori は取得済みファイルを再利用する。
- 検証は中断の判定と保持数をアプリ単体テストで確認し、ロック後の継続・再開は Gemma と Irodori をまとめて [既存の実機確認](verification/2026-12-13-gemma-irodori-voice-check.md#画面ロック後の継続と再開fr-15) の 1 項目に含める。
- 影響要件は FR-15。CI と実機は未検証。

## ADR-064 Irodori の合成を 1 文先読みし、最初の文は読点で短く切って読み上げる

- 背景は、build 36 の段階実行（iPhone 17e）で最初の再生開始まで 13.830 秒かかり、所有者が「遅すぎる」と判定したこと。要件は、話し始めるまでの待ち時間が会話として我慢できる範囲になること。
  - 初回トークンは 3.837 秒、生成は 47 トークンで 38.588 tok/s なので、生成完了は約 5.1 秒と計算できる。残りの約 8.7 秒は Gemma の解放、Irodori のロード、最初の文の合成、再生の準備に使われているが、内訳は記録がなく分からない。
- 内訳を測るため、生成完了と読み上げ開始の時刻（初回トークンと同じ起点）、最初の合成で SDK が返す `loadMS` と `synthesisMS`（秒に換算）を記録する。測定ログに足すのは `generation_done_s`、`speak_start_s`、`first_load_s`、`first_synthesis_s` の数値だけとする（ADR-026 / ADR-061）。
- 再生中に次の 1 文を合成する。ADR-057 の「合成と再生は文ごとに直列化」はこの決定で置き換える。合成同士と再生同士は直列のままで、先読みは 1 文に限る。先に合成が終わった文は「再生待ち」と表示する。段階実行では、これまでどおり Gemma の解放後に Irodori のロードと合成を始める。
  - 停止、2 回目のメモリ警告、可用量の下限割れでは、再生と先読みの両方を取り消す。
  - 停止フェーズは、合成中なら再生と重なっていても「Irodori 合成」、再生だけなら「音声再生」とする。合成のエラーを再生のエラーとして扱うと、本文を含みうる `errorDescription` が画面に出るため（ADR-061）。再生の失敗は、進行中の先読み合成が終わってから表示される。
- 最初の文だけを最初の読点で 2 つに分け、読点までを先に合成する。読点までが 8 文字未満（読点を含む）なら分けない。生成の指示にも「最初の一文は短くしてください。」を足す。分けた場合、`s1` の RTF と音声秒数は文の前半だけの値になるので、build 36 以前の `s1` とは直接比べられない。
- 先読みが効くのは 2 つ目以降の文の間で、最初の再生開始は早まらない。最初の再生に効くのは文を短くする変更だけで、短縮幅は、合成時間が文の長さにどれだけ比例するかによる。ロードが大半を占めていれば、この変更だけでは要件に届かない。
- `useWideDecoder` と SDK の更新（Fast Decoder など）は、音質と依存の固定への影響が未検証なので採用しない。内訳を見たうえでの次の候補とする。
- 検証は `SentenceStreamSplitterTests`（最初の文の分割）。先読みと停止は実機専用コードなので、[実機](verification/2026-12-13-gemma-irodori-voice-check.md)で確認する。CI と実機は未検証。
- 影響要件は FR-14、FR-06（停止）、第0章 0.1（測定ログに本文を入れない）、0.4（既存の実機確認に含める）、9.2。

## ADR-065 設定と検証の項目を現役のものに絞り、モデルの容量と削除を 1 画面にまとめる

- 背景は、所有者が 2026-12-27 に、使い終えた検証項目を外すことと、モデルが端末の容量をどれだけ使っているかを 1 か所で分かるようにすることを指示したこと。
- 設定から外すもの
  - 「1往復テスト」: Phase 0-5 の一時検証。チャット画面が後継。
  - 「ビルド情報」: Phase 0 のリンク確認用の表示。`SDKLinkCheck` とそのテストは残す。
- MLX 検証画面から外すもの
  - 測定サマリー: スクリーンショット用。測定ログ欄が後継。`MeasurementSummary` も外す。
  - モデル: モデル管理画面と重複していた。
  - メモリ: 手動の記録。Gemma + Irodori の検証が自動で測る。
  - 要約テスト: 日誌の要約が後継。サンプル文とログ行の整形も外す。
  - 音声 30 秒テスト: 文字起こし精度チェックが後継。単独の「アセットを導入」もなくなるので、日本語の音声データは「二言語」欄か、チャット・日誌・会議の画面から入手する。`SpeechCapture.termCorrectionCount` は数え続けるが、表示とログの読み手はなくなる。
- 残すが、外すかどうかは所有者の判断を待つもの: 文字起こし精度チェック（A〜C と実験系列 E）、測定ログ欄、二言語ゲート欄。
- 「モデル容量・管理」を設定の独立した欄に置き、入口の行に合計を出す。画面では合計と空き容量、モデルごとの実使用量と状態を並べる。対象は `MLXModelRegistry.all`、PLaMo、Irodori、大物モード（ファイルがあるときだけ）、`Models` 配下に残った未知のディレクトリ（「その他」）。大物モードを詳細画面に入れないとした設計書（2026-12-06）のうち、容量の表示と削除はこの決定で置き換える。
- 使用量はファイルの割当サイズの合計で、画面を開いたときと取得・削除の後にバックグラウンドで計算し直す。取得処理が一時領域に置くファイルは数えない。
- 削除の導線はこの画面に一本化し、設定のモデル行と翻訳エンジン欄からは外す。例外は Gemma + Irodori の検証画面で、並行する枝（PR #30）が変更中のため、画面内の削除ボタンを残す。
- 「その他」の削除は `Models` より下の実在するディレクトリに限る。`..` を含むパス、リンクを経由するパス、既知のモデルと重なるパス（その親と中を含む）は拒否する。
- Gemma の旧取得元（ADR-062）は、この画面を開いて Gemma の状態を確認した時点でも自動で消える。「その他」に出るのは、その削除に失敗したとき。
- 削除のログにはモデル名と容量だけを残す。未知のディレクトリは名前を書かず、容量だけを書く。
- 検証は `ModelStorageTests`（合計、存在しないディレクトリ、未知のディレクトリの列挙、削除対象の検証）。CI と実機は未検証。
- 影響要件は FR-15、第0章 0.1（測定ログに本文を入れない）、0.4、8 章（ローカルモデル管理）。

## ADR-066 chibi-tts を既定の声にし、最初の文から喋り始める。使っていないモデルは 1 回だけ自動で消す

- 背景
  - ADR-058 は、実機で速度・メモリ・声を確かめるまで chibi-tts を既定にしないとしていた。ビルド 39 の iPhone 17e で、最初の再生開始まで 2.153 秒（生成完了まで 1.799 秒、合成と再生の準備が約 0.35 秒）だった。声は所有者が「全然良かった」と判定し、条件が揃った。
  - 所有者が 2026-12-27 に、chibi を既定にすること、生成完了を待たずに最初の文で喋り始めること、既定でなくなった Irodori と使っていない試行モデルを次のアップデートで自動削除することを指示した。

### 声の既定と喋り始め

- 音声エンジンの既定を chibi-tts にする。Irodori は選択肢として残し、検証画面からいつでもダウンロードできる。ADR-058 の「既定の声にしない」はこの決定で置き換える。
- 実行モードの既定をエンジンごとに決める。chibi は同時常駐、Irodori は段階実行とし、エンジンを選び直すとモードもその既定に戻る。段階実行を既定とした ADR-060 は、Irodori を選んだときの決まりとして残る。chibi でも段階実行は選べる。失敗したときに、生成と読み上げのどちらが原因かを切り分けるため。
- 読み上げる単位が確定するたびに合成へ渡し、残りの生成と並行して合成・再生する。単位は ADR-064 のまま（文ごと、最初の文だけ読点で 2 つに分ける）で、確定を早める。これまでは最初の文が終わってから読点で分けていたが、読点の後の 1 文字目が届いた時点で前半を渡す。
- 合成の先読みは、chibi でも 1 文にする（ADR-064 と同じ）。再生が生成に追いついたら、次の文が確定するまで待つ。停止と、メモリ警告・可用量の下限割れによる停止では、生成・合成・再生・先読みをすべて取り消す。
- 順序、先読み、取り消しの処理は `SpeechPipeline` に分け、Irodori と chibi で共用する。実機専用のコードから切り離したので、シミュレータのテストで確かめられる。
- 開始前チェックの必要メモリは、chibi の同時常駐では Gemma と chibi の見積もりの合計に 512 MiB を足した値になる。chibi の 64 MiB は、同時常駐での増分を実機で測っていないので仮値のままとする。
- 「最初の再生開始まで」の起点は、これまでどおり Gemma のロード後とする。内訳に「最初の文の確定まで」（ログは `first_segment_s`）を足し、chibi でも「最初の文の合成」を記録する。同時常駐では「生成完了まで」が「最初の再生開始まで」より後になることがある。
- 本線のチャット・日誌・会議には音声合成の接続がまだない。今回の既定化は検証画面だけに効き、本線への接続は別の判断とする。

### 使っていないモデルの自動削除

- このビルドを入れて最初に画面が出たときに、1 回だけ実行する。
- 残すもの
  - 既定のローカルモデル（Qwen2.5 1.5B）と、設定で選んでいるローカルモデル。既定を残すのは、選択を読めないときにアプリが既定へ戻るため。Claude や Apple を選んでいても、日誌などが使うので残す。
  - Gemma 4 E2B と chibi-tts
  - PLaMo（翻訳エンジンに PLaMo を選んでいるときだけ）
  - 大物モードのモデル（全ファイルの照合が済んでいるときだけ）。途中まで取得したものは消す。照合済みの約 20 GB は、所有者の指示が「部分取得ファイル」だったので対象に含めない。
- 消すもの: 上に当てはまらない `Models` 配下のディレクトリすべてと、Irodori。前者は、選んでいない候補モデル、選んでいない PLaMo、未知の残骸を含む。
- 削除は `ModelStorage.deleteUnknown`（ADR-065）のパス検証を必ず通す。Irodori は `Models` の外（`IrodoriValidation`）にあるので、このディレクトリ 1 つだけを例外とし、同じ検証を通す。日誌・会議などのデータには触れない。
- chibi の保存先は `Models/chibi` で、これまでは容量画面の「その他」に出ていた。既知のモデルとして登録し、容量画面に専用の行を足す。
- 1 回だけの保証は、削除を始める前に実行済みの印を保存することで行う。途中でアプリが終了しても、削除に失敗したものがあっても、自動ではやり直さない。後から取り直した Irodori や候補モデルを消さないことを優先した。残ったものは容量画面から手動で消せる。
- 実行の時機は `App.init` ではなく、画面が出たときとする。端末のロック解除前にアプリが起動されると、保存した選択を読めず、使っているモデルを消すおそれがあるため。
- 結果は 2 か所に残す。容量画面の「使っていないモデルの自動削除」に、空いた容量、消したもの、消せなかったもの、残したものを出す。測定ログには `model.cleanup` の 1 行を残す。ログに書くのは件数、バイト数、既知のモデルの識別子だけで、未知のディレクトリは `other` とする（ADR-026）。画面の記録は測定ログとは別に保存するので、ログを消しても残る。

### 検証と影響

- テストは `SpeechPipelineTests`（生成中の再生開始、順序、先読み 1 文、待ち、取り消し）、`SentenceStreamSplitterTests`（分け方が変わらないこと）、`GemmaIrodoriValidationPolicyTests`（既定と見積もり）、`ModelCleanupTests`（残す・消すの判定、1 回だけの保証、記録）、`ModelStorageTests`（chibi の扱い）。
- CI と実機は未検証。[実機の手順](verification/2026-12-27-chibi-tts-check.md)で、最初の再生開始までの秒数、文のつなぎ目、自動削除の結果を見る。
- 影響要件は FR-06（停止）、FR-14、FR-15、第0章 0.1（端末内で完結、ログに本文を入れない）、0.2 / 0.3（検証画面に限る例外。ADR-057）、0.4、9.2。端末外へ出る経路は増えない。

## ADR-067 チャットの返答と日誌の要約を chibi-tts で読み上げる（本番化）

- 背景: ADR-066 までの読み上げは検証画面だけで動き、本線への接続は別の判断としていた。所有者が 2026-12-27 に「続けて　本番の機能に仕上げよう」と指示したので、チャットと日誌に接続する。要件第0章 0.2 / 0.3 に対する所有者指示の例外を、検証画面（ADR-057 / ADR-058）からチャットと日誌の読み上げまで広げる。

### 決定

- チャットの返答は、既定で自動的に読み上げる。設定の「チャットの返答を読み上げる」でいつでもオフにできる。
- 声のモデルが未取得なら、読み上げを試みない。設定・チャット・日誌に、既存の取得画面（Gemma + Irodori 同時実行検証）へのリンクを出す。ダウンロードは自動では始めない。
- 日誌の要約は、記録の詳細画面のボタンを押したときだけ読む。要約の生成は裏で走ることがあり、自動で読むとうるさいため。ボタンを出すのは、原文とは別に要約を持つ記録（会議の要点を含む）だけとする。
- 会議画面は範囲外とする。録音・文字起こしと音声の出力が競合するため。
- 声は yamato と mio から設定で選び、保存する。既定は yamato。
- 金庫の原則（第0章 0.1）を守る。合成は端末内だけで行い、端末外へ出る経路は増えない。Claude を選んだときも、受け取った返答を端末内で合成する。読み上げは測定ログに何も書かない。

### 動き

- `ReadAloudController` が、読み上げを 1 つだけ受け持つ。新しい読み上げを始めると、前の読み上げは止まる。モデルは最初の読み上げで読み込み、以後は使い回す。
- 端末内モデルの返答は、生成中に最初の文から読む。Claude の返答は一括で届くので（ADR-015）、届いてから読む。単位の切り方と 1 文の先読みは ADR-064 / ADR-066 のまま。
- 端末内モデルは途中で返答を書き換えることがある。書き換わったら、共通する部分は読み直さず、違う文から続ける。まだ読んでいない古い文は読まない。
- コードブロックは読まない。小さいモデルがツール呼び出しの代わりに書く JSON も、コードブロックに入っていれば読まれない。
- 次のときに、合成・先読み・再生をまとめて止める。
  - 「止める」を押した。その返答の続きが生成されても、読み上げは再開しない。
  - 返答の生成を止めた、または生成に失敗した。
  - 次のメッセージを送った。
  - 画面を離れた、またはアプリが背面に回った。背面での音声再生の権限は会議の録音のためのもので、読み上げには使わない。
  - 電話などの割り込みがあった、またはイヤホンが外れた。
- 録音を優先する。会議や音声入力の録音中は読み上げを始めず、読み上げ中に録音が始まったら読み上げを止める。両者は同じ `AVAudioSession` を使うので、読み上げの終了処理が録音を切らないよう、録音中はセッションを解放しない。
- モデルの読み込みや合成に失敗したら「読み上げできませんでした」と出して終わる。自動ではやり直さず、次の読み上げで 1 回だけ試す。
- 過去の返答は、各返答の操作列にあるスピーカーのボタンで読む。自動の読み上げをオフにしていても使える。
- 再生は `SpeechAudioPlayer` に切り出し、検証画面と共用する。再生カテゴリは検証画面と同じ `.playback` なので、消音モードでも声が出る。うるさいかどうかは実機で判断する。

### 検証と影響

- テストは `ReadAloudControllerTests`（読む順序、書き換え、停止、新しい読み上げの開始、割り込み、録音中、未取得、読み込み失敗、チャットとの接続）、`ModelSettingsTests`（既定値と保存）、`SentenceStreamSplitterTests`（コードブロック）。音声セッションの扱いは自動テストの対象外で、実機で確かめる。
- CI と実機は未検証。[実機の手順](verification/2026-12-27-chibi-tts-check.md#チャットと日誌の読み上げadr-067)。
- 影響要件は FR-01、FR-06（停止）、FR-11、FR-14、FR-15、第0章 0.1、0.2 / 0.3（所有者指示の例外）、0.4。

## ADR-068 保存した記録を編集できるようにし、会議を途中保存する。直した語は辞書に覚えさせる

- 背景: 擬似佐事レビュー（シボ、2026-12-28、★2.0）で、保存した記録を直せないこと、会議の保存が終了時の 1 回だけで途中で落ちると全文が消えること、保存に失敗した画面で「会議を開始」を押すと未保存の全文が消えること、辞書が正しい「企画」まで「規格」に変えることを指摘された。所有者が 2026-12-28 に対応を承認した。

### 記録の編集

- 記録の詳細画面に「編集」を置く。見出しと、本文・原文のどちらか一方を 1 画面に出し、切り替えて直す。対象は日誌、会議、チャットのメモのすべて。
- 直した記録には日時を残し（`editedAt`）、一覧と詳細に「編集済み」と出す。直す前の文章は残さない。
- SwiftData のスキーマを V3 に上げる。足すのは省略可能な `editedAt` だけなので、軽量移行で済む。V2 の `JournalEntryRecord` は、端末にあるストアと照合できるように `PocketAgentSchemaV2` の中へ写して凍結した。

### 会議の途中保存

- 発言が確定するたびに、会議を記録として保存する。翻訳と要点が付いたときも保存する。保存は 1 つずつ行い、保存中に届いた分は次の 1 回にまとめる。
- 保存先は別ファイルではなく、最初から日誌のストアにする。1 つの会議は 1 つの id に上書きする（`JournalStore.upsert`）。落ちた後の復元処理が要らず、次の起動でそのまま一覧に出て、検索も編集もできるため。ロック中の書き込みは ADR-053 のファイル保護の範囲で行う。
- 終了するまでは見出しの末尾に「（途中まで）」を付け、「終了」の保存で外す。途中で落ちた会議には付いたまま残る。
- 書きかけの会議は記録一覧に出さない。直したり消したりしても、次の途中保存で元に戻るため。チャットからの検索には途中の内容も当たる。Claude を選んでいれば、ADR-040 の経路で会議中の内容も送られうる（これまでは終了後だけだった）。
- 途中保存に失敗したら会議画面に出し、次の発言か、アプリに戻ったときにやり直す。文字起こしは止めない。
- 終了時の保存に失敗した会議は、メモリに残す。「会議を開始」を押したら確認を出し、「保存せずに開始」を選ばない限り消さない。選んだ場合も、途中保存できた所までは記録に残る。

### ユーザー辞書

- 音声の記録を編集すると、直した語を画面の下に「先幅 → 線幅」の形で出し、「辞書に覚える」の 1 タップで登録する。1 回の編集で出すのは 3 件まで。変わった文字の前後を、同じ文字種が続く範囲（漢字、カタカナなど。助詞で切る）まで広げて 1 語とみなす。書き足しや削除だけの変更は出さない。
- 登録した語は、以後の確定テキストに `TermCorrector` の組み込みの規則の後で適用する。日誌、チャットの音声入力、単言語と二言語の会議に効く。組み込みの規則が間違えた場合も、所有者の訂正が最後に勝つ。
- 文脈は見ずにいつも置き換えるので、危ない語は登録させない。1 文字の語、4 文字未満のひらがな、数字だけの語と、文脈の条件が要る「企画」が当たる。それ以外の普通の語は登録できるので、合わなければ辞書から消す。
- 保存先は端末内の `user-terms.json`。バックアップから除外し、ファイル保護を付ける。読めないときは上書きしない。「全データ削除」で消える。語はログに書かない（ADR-026）。
- 確認と削除の画面は、記録画面の右上の本のアイコンから開く。設定画面は並行する PR #39 が変更しているので使わない。
- 固定文 A〜C と実験系列 E の測定には、ユーザー辞書を使わない。端末ごとに物差しが変わるため。

### 「企画→規格」の条件

- 直後が「を超え」「が超え」「外」「値」であることに加え、同じ文の前後 40 字以内に測定の語（線幅、先幅、膜厚、寸法、公差、測定、計測、ばらつき）があるときだけ直す。ADR-049 に過剰補正の既知候補として残した「前回の企画を超える反響」「企画外の出し物」は変わらなくなる。
- 引き換えに、測定の語がない「企画外の値です」のような文は直らなくなる。正しい文を壊さない方を優先した。
- 認識エンジンが文の途中で結果を区切ることがあるので、直前に認識した文章も文脈として読む。測定（`TranscriptionExperiment` / `ExperimentCheck`）も同じ条件にそろえた。
- 実験系列 E の文面は変えていない。

### 検証と影響

- テストは Core の `TermCorrectorTests`（発動しない文、固定文 C の補正 4 件の維持、区切りをまたぐ文脈）、`UserTermTests`、`JournalStoreTests`、App の `MeetingCheckpointTests`（途中保存、開き直したストアからの復元、失敗と再試行、未保存の保護）、`UserTermStoreTests`（登録、適用、削除）、`JournalPersistenceTests`（編集、V2 からの移行）、`TranscriptionExperimentTests`（区切られた C）、`BilingualTermCorrectionTests`。
- CI と実機は未検証。公式値（A 2.44% / B 0.00% / C 0.00%）が変わらないことは、保存済みの認識テキストを使う単体テストの範囲で確かめる。実機での測り直しはしていない。
- 影響要件は FR-10、第0章 0.1（端末内、ログに本文を入れない）、0.2（文字起こし）、0.4、9.3。端末外へ出る経路は増えない。ADR-040 の経路で送られうる範囲は、上に書いたとおり会議中の内容まで広がる。

## ADR-069 アプリにロックを付け、Claude への切り替えを毎回確認する。終了していない会議はチャットに渡さない

- 背景: 擬似佐事レビュー（シボ、2026-12-28、★2.0）で、金庫なのに鍵がないこと、確認なしの 1 タップで Claude に切り替わり、続きの会話の履歴も送られることを指摘された。ADR-068 の途中保存で、会議中の内容が Claude に送られうる問題も残っていた。所有者が 2026-12-28 に対応を承認した。ADR-053 の案 C（Claude を選んだときは日誌・会議も送る）は変えない。

### ロックの既定と導入

- 既定はロックあり。ただし、入れた直後に説明なしで Face ID を求めず、最初の 1 回だけ「アプリをロックしますか？」を出す。「ロックする」を主ボタンにし、答えるまで中身は出さない。既に使っている人にも、更新後の初回に同じ画面が出る。
- 「ロックせずに使う」も選べる。後から設定の「アプリをロック」で変えられる。オンにするときもオフにするときも認証を求める。開いたままの端末を手にした人が、ロックを外せないようにするため。
- 設定は UserDefaults ではなく Keychain に置く。端末を再起動した直後の、一度もロックを解除していない状態では、UserDefaults は「未設定」と区別できず、最初の質問が出て素通しになりうる。Keychain はエラーになるので、読めないときはロックありとして扱う。
- 「全データ削除」ではロックの設定を変えない。Keychain に置くので、アプリを入れ直しても前の設定が残る。

### 認証とロックの時機

- 認証は `deviceOwnerAuthentication` を使う。Face ID が使えないとき（未登録、許可しなかった、失敗が続いた）は、iPhone のパスコードに切り替わる。パスコードも未設定なら、その旨を表示してロックしたままにする。素通しはしない。パスコードを設定すれば開ける。
- 起動時と、背面に回るたびにロックする。猶予時間は設けない。LINE で共有して戻ったときも認証が要る。
- 通知センターを開いたときなどの一時的な非アクティブ状態ではロックしない。Face ID の画面自体がこの状態を起こすため。
- 認証の画面は、起動と復帰のたびに 1 回だけ自動で出す。取り消したら「ロックを解除」で出し直す。認証中に背面へ回ったら、その認証の結果は使わない。
- 起動時は、認証に成功するまで中身の画面を作らない。復帰時は、別のウィンドウで全面を覆う。画面の上に重ねるだけでは、開いているシートが覆いより前に出るため。中身の画面は残るので、書きかけの文章は消えない。覆いを出せなかったときは、中身の画面を破棄する。
- 覆いは背面に回る通知の中で出し、アプリ切り替え画面の写真にも中身が写らないようにする。
- ロックは画面を隠すもので、データを暗号化するものではない。保存ファイルの保護は ADR-053 のまま。

### ロック中に止めるもの

- 止めるもの: チャットの回答の生成（Claude を含む）、チャットと日誌の音声入力、会議の要点作り、検証画面の録音・生成・読み上げ。途中の回答は保存しない。
- 日誌の録音は、ロックした時点までの文章を下書きに保存し、解除後に保存画面を開く。チャットの音声入力は、入力欄に残す。
- **会議の録音と文字起こしは止めない。** 指示は「録音等の裏動作も止める（既存の背面停止と整合）」だった。会議は「ロック中も録音は続く」機能として作ってあり（`UIBackgroundModes=audio`）、止めると iPhone の画面を消すだけで会議の記録が途切れる。ロック画面には「会議を録音中」とだけ出し、内容は出さない。
- PR #39 の読み上げはこの枝にない。取り込むときは、`onAppLock` で読み上げも止める。

### Claude への切り替えの確認

- 端末内モデルから Claude へ切り替えるときに確認を出す。送られるのは、これから入力する文章、その会話の直近のやりとり、保存済みのメモと日誌・会議の内容の一部で、送り先は Anthropic と書く。キャンセルしたら切り替わらない。端末内モデルへ戻すときと、選択中の Claude をもう一度押したときは出さない。
- 初回だけでなく毎回出す。切り替えるたびに、端末内だけで話してきた会話の履歴が新しく送る対象になるため。送信のたびではなく切り替え時だけなので、1 タップ増えるうるささは受け入れる。
- 既に Claude を選んでいる人には、更新しても確認は出ない。チャットの注意書きは従来どおり出る。

### 終了していない会議

- 見出しが「（途中まで）」で終わる音声の記録は、チャットの日誌検索、直近の日誌、メモ検索ツールの対象から外す。Claude だけでなく端末内モデルにも渡さない。「終了」して保存すれば、従来どおり対象になる。ADR-068 の「チャットからの検索には途中の内容も当たる」は、この決定で置き換える。
- 録音中かどうかではなく、保存された見出しで判定する。アプリが落ちた後や、終了時の保存に失敗したときも同じ判定になる。
- 途中で落ちた会議も対象外のまま残る。記録の詳細画面にその旨を出し、見出しの「（途中まで）」を消せば対象になる。

### 検証と影響

- 判定は Core の `AppLockMachine`、`ModelSwitchRule`、`JournalEntry.isUnfinishedMeeting` に切り分けた。テストは Core の `AppLockMachineTests`、`ModelSwitchRuleTests`、`JournalStoreTests`、Runtime の `JournalLookupTests`、App の `AppLockControllerTests`、`MeetingCheckpointTests`。
- CI と実機は未検証。Face ID、復帰時の覆い、アプリ切り替え画面は CI では確かめられないので、[実機の手順](verification/2026-12-28-app-lock.md)で見る。
- 影響要件は FR-02、FR-06、第0章 0.1、0.4、9.1、9.3。端末外へ出る経路は増えず、ADR-068 で広がった範囲は元に戻る。

## ADR-070 設定を 1 画面・5 行にまとめ、最初の録音までの準備を 1 つのボタンにする

- 背景: 擬似佐事レビュー（シボ、2026-12-28、★2.0）で、設定が 7 区分・約 21 行で画面 2 枚分あること、検証の入口が開発者モードを切っていても全員に出ること、音声認識データがない端末では最初の録音まで 6 タップかかり、取得中に何も表示されないこと、要約画面が存在しない「設定タブ」を案内していることを指摘された。所有者が 2026-12-28 に対応を承認した。
- 番号: 067 は PR #39（チャットの読み上げ）が使っているので飛ばす。

### 設定の行

- 設定の表は次の 5 行だけにする。どの行も下の画面へのリンクで、今の状態を右に出す。

  | 行 | 右に出すもの | 下の画面にあるもの |
  |---|---|---|
  | モデル | 選択中のモデル | モデルの選択とダウンロード、モデル容量・管理、翻訳エンジン |
  | 声 | 声のモデルの有無 | 声のモデル（chibi-tts）のダウンロード |
  | 金庫 | ロックのオン・オフ | アプリのロック、全データ削除 |
  | クラウド | API キーの有無 | API キー、Claude のモデル ID |
  | 開発者 | 開発者モードのオン・オフ | 開発者モード、検証画面の入口、測定ログの送信先 |

- 行は「何についての設定か」で分けた。翻訳エンジンはモデルを選んでダウンロードする操作なので「モデル」に、全データ削除は端末内の記録を守る・消す操作なので「金庫」に入れた。
- ロックの切り替えを表に直接置く案は採らなかった。オンにもオフにも認証があり、失敗の理由や説明を出す場所が要るため。引き換えに、ロックの切り替えは 1 タップ増える。
- 機能は消していない。ADR-065 で設定の入口に出した「モデル容量・管理」の合計は「モデル」の画面へ、ADR-069 のロックの切り替えは「金庫」の画面へ移る。
- 行を増やしたくなったら、下の画面に足す。5 行を超えないことは Core の `SettingsLayoutTests` で確かめる。文字サイズをかなり大きくしたときだけは、表もスクロールする。

### 検証の入口

- 「Gemma + Irodori 同時実行検証」と「MLX 検証」の入口は、開発者モードがオンのときだけ「開発者」の画面に出す。
- chibi-tts はこれまで検証画面でしか取得できなかったので、「声」の画面でも取得できるようにした。Irodori の取得は検証画面だけなので、開発者モードが要る。

### 最初の録音までの準備

- 音声認識データがないか、マイクと音声認識の許可がないときは、「ダウンロードして録音を始める」（許可だけなら「許可して録音を始める」）を出す。1 回押すと、許可の確認、データの取得、録音の開始まで続けて進む。日誌、チャットの音声入力、会議で同じ処理（`RecordingSetup`）を使う。
- マイクのボタンと「会議を開始」も、データがない状態で押せるようにする。ボタンに通信のことが書かれていないので、確認を 1 回出してから同じ処理に入る。
- 許可を先に聞く。断られたときに無駄な通信をせず、許可した後は画面を見ているだけで録音まで進むため。
- 取得中は進み具合を % で出す。システムがまだ進み具合を返さないうちは「ダウンロード中」とだけ出す。取得中は画面の自動ロックを止める（ADR-063 と同じ仕組み）。
- 取得中に画面を離れるか、アプリがロックされるか、背面に回ったら、録音は自動では始めない。見ていない間にマイクが開かないようにするため。取得は止めないので、戻ってから自分で録音を始められる。
- 取得を中断するボタンは置かない。取得はシステムの処理で、アプリから取り消したときの動きを確かめていないため。

### 案内文

- 設定の場所を指す案内は、行の名前から組み立てる（`SettingsRow.place`）。名前を変えても案内がずれない。直したのは、要約画面、API キーとモデルのエラー、PLaMo、会議の翻訳、モデル容量の画面、ロックの最初の質問、検証画面の案内。
- 要約画面はシートで、そこからは設定を開けない。「後で続ける」で閉じて、記録画面の右上の歯車から開く順で案内する。
- チャットの「設定でダウンロードする」は、設定の表ではなく「モデル」の画面を直接開く。

### PR #39 を取り込むとき

- この枝に PR #39 は入っていない。「声」の画面には、今は声のモデルの取得だけがある。
- 取り込むときは、読み上げのオン・オフと声の選択を `VoiceSettingsView` に入れ、`SettingsView` の `readAloudSection` は使わない。`VoiceModelLink` の行き先は検証画面から `VoiceSettingsView` に替える。検証画面のままだと、開発者モードがオフの人も検証画面に入れてしまう。

### 検証と影響

- テストは Core の `SettingsLayoutTests`（行の構成、表示する値、検証の入口、案内文）と `RecordingSetupMachineTests`（準備の状態の移り変わり）、App の `RecordingSetupTests`（許可・取得・録音の順、失敗と再試行、画面を離れたとき）。
- CI と実機は未検証。進み具合は `AssetInstallationRequest` の `progress` から読む。このプロパティは手元で資料を確認できていないので、CI のビルドで確かめる。[実機の手順](verification/2026-12-28-settings-and-first-recording.md)。
- 影響要件は FR-02、FR-09、FR-15、第0章 0.1、0.2（文字起こしの入口）、0.4、8 章（設定）。音声認識データの取得は以前からある経路で、端末外へ出る経路は増えない。測定ログに書く項目も増やしていない。

## ADR-071 自動読み上げは消音に従い、明示した読み上げは消音時も鳴らす

- 決定日：2026-12-28
- 金庫を掲げるアプリとして、人前でチャットの返答が意図せず漏れるのを防ぐ。自動再生には AVAudioSession の `.ambient` を使う。
- 要約・過去の返答のボタンと検証画面の再生は、利用者が明示して声を求める操作なので `.playback` を使う。
- アプリのロック時には読み上げを停止する。会議の録音は従来どおり続ける。
