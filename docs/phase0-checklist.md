# Phase 0 チェックリスト（技術スパイク）

完了条件（要件12章）: **CIビルド成功・実機で2つのモデル経路を確認**。

凡例: [x] 完了（証跡あり） / [~] 実装済み・未検証 / [ ] 未着手

## 0-1 リポジトリ・設計
- [x] 要件書を全文確認
- [x] `docs/architecture.md` / `docs/decisions.md` / `docs/test-plan.md` 作成
- [x] AgentRunKit v6.1.0 の tag / Package.swift / 主要型シグネチャをソースで確認（ビルドではない）

## 0-2 プロジェクト・CI
- [x] XcodeGen `project.yml`（iOS 26, Swift 6, AgentRunKit exact 6.1.0）
- [x] 最小 SwiftUI アプリ（シミュレータ向けビルドのみ。実機未確認）
- [x] `PocketAgentCore` パッケージ + LINE URL ユニットテスト
- [x] GitHub Actions macOS CI（secret scan / swift test / xcodebuild build / test）
- [x] GitHub へ push（`beesan82/pocket-agent-ios`, commit `cc13b32`）
- [x] CI 初回成功（AT-12）— 2026-10-18、ユーザーが Actions 画面で確認。ログは未取得
- [x] 生成された `Package.resolved`（Artifact `ci-evidence`）をコミットし、アプリの解決にも使用・ずれ検知（run 39101910024）
- [x] CI ログから実際の Xcode / Swift 版を記録（Xcode 26.6 / Swift 6.3.3、runner macos-26）

## 0-3 AgentRunKit iOS ビルド
- [x] `AgentRunKit` と `AgentRunKitFoundationModels` をリンクし、ソースで存在を確認した型だけを参照（`SDKLinkCheck.swift`）
- [x] CI で上記がビルドでき、`SDKLinkCheckTests` が通ることを確認（commit `cc13b32`）

## 0-4 FakeLLM
- [x] `AgentRunKitTesting.TestLLMClient` の API をソースで確認 → 台本どおりの応答を返せないので不採用（ADR-007）
- [x] 自前 FakeLLM `ScriptedLLMClient` + `AgentRunner`（`Packages/PocketAgentRuntime`）
- [x] ツール呼び出し・承認拒否・セッション承認の格下げ・キャンセル・反復上限のテスト（AT-05, 08, 09 の土台）— CI run 39098564327 で 9/9 合格（`swift test`, macOS）
- [x] アプリ全体（Xcode）のビルドに PocketAgentRuntime を含めて成功 — run 39099104631（commit `8cbde12`）、Xcode 26.6 (17F113) / Swift 6.3.3。Core 8 + Runtime 9 + App 2 テスト合格

## 0-5 モデル経路 1 往復
設計: `docs/superpowers/specs/2026-10-18-phase0-5-model-adapters-design.md` / 計画: `docs/superpowers/plans/2026-10-18-phase0-5-model-adapters.md`

- [x] Core: `ModelChoice` / `ModelUnavailableReason` / `CredentialStore` / `ModelBackendResolver`（Apple 選択時はキーを読まず Claude を生成しない・フォールバックしない）— CI run 39101123691 で 17/17 合格
- [x] ClaudeAdapter（`AnthropicClient` を包まずに返す）+ `LLMErrorDescriber` — URLProtocol スタブ経由で `AgentRunner` 1 往復・`x-api-key` 送信・401 文言を確認（Runtime 16/16 合格、同 run）
- [x] `KeychainCredentialStore`（Security）保存・上書き・削除 — シミュレータで合格（同 run。アドホック署名が必要だった: 無署名では -34018、run 39100885741）
- [x] `AppleLocalAvailability`: `SystemLanguageModel.Availability` → 理由の写像 — シミュレータで合格（同 run）
- [x] 設定画面（キー入力・保存・削除、モデル選択、Apple 不可時は選択不可＋理由表示）と 1 往復テスト画面 — **ビルドのみ確認。画面操作は未検証**
- [ ] ClaudeAdapter: 実 API キー（Keychain 入力）で 1 往復 — **実機未検証**（TestFlight 未接続）
- [ ] AppleLocalAdapter: 実機での availability 判定 + 1 往復 — **実機未検証**（Apple Intelligence 対応実機が必要）
- [x] Apple ローカル向けツール承認ゲート `ToolApprovalGate`（ADR-009）— Runtime テスト 8 件合格（run 39101910024）
- [ ] 型付きツールを 1 件呼び出し（実モデル）— **実機未検証**。アプリにツール未接続

## ゲート / ブロッカー
- 実機検証の手順（TestFlight 接続後）: 設定でキー保存 → チャットで 1 往復（Claude）→ 設定で Appleローカル → チャットで 1 往復（機内モードでも応答すること、AT-02/AT-14）→ Claude に戻して再送信（AT-04）。1往復テスト画面は ADR-065 で外した
- Apple Developer Program 契約・Bundle ID・TestFlight（実機検証に必須）
- Apple Intelligence 対応 iPhone の有無（要件15章で未確認）
- Anthropic API キー（ユーザーが端末上で入力。チャットやリポジトリに貼らない）
- AgentRunKit がビルド不能な場合: 「薄い独自 Agent Runtime + Apple Foundation Models」を代替案として提示し、**承認を得てから**切り替える

## Phase 1（プレーン版）: チャット・メモ・LINE返信
設計: `docs/superpowers/specs/2026-10-18-phase1-chat-memo-line-design.md` / 計画: `docs/superpowers/plans/2026-10-18-phase1-chat-memo-line.md`
最終 CI: run 39114462235（commit `2f6077e`）— Core 31 / Runtime 54 / App 37 テスト合格、ビルド成功。

### 実装済み（CI で自動テスト合格。いずれも実機では未確認）
- [x] Task 1 メモ（`Note` / `NoteStore` / `InMemoryNoteStore`、`appInternalDelete`）— `bb5209f..7b64ac7`、RED 39108346748 / GREEN 39108395807
- [x] Task 2 `ShareFlow`（送信完了状態なし、AT-07）— `..763732d`、RED 39108702446 / GREEN 39108753238
- [x] Task 3 `ConversationApprovals`（会話単位の許可、ADR-013）— `..8b97846`、RED 39109080032 / GREEN 39109172255
- [x] Task 4 メモツール 4 種（ADR-014）— `..42e3b38`、RED 39109560120 / GREEN 39109697611
- [x] Task 5 `ConversationContext`（履歴の上限・システムプロンプト）— `..3c14c25`、RED 39110047063, 39110149495 / GREEN 39110240692
- [x] Task 6 SwiftData 永続化（会話・メモ・全削除）— `..e625472`、RED 39110953066 / GREEN 39111458131
- [x] Task 7 `ChatSession` / `ApprovalBroker`（承認の直列化）— `..1f41596`、RED 39112006112 / GREEN 39112331406
- [x] Task 8 画面一式（会話一覧・チャット・承認・返答操作・メモ・設定）— `..1620625`、レビュー修正後 CI 39113298313
- [x] 最終レビュー修正（C1 Apple 畳み込みプロンプト、I1 id 指定の拒否、I2 LINE ダイアログ、I4 バナー文言、M1〜M3）— `1620625..2f6077e`、RED 39114116464, 39114202188 / GREEN 39114462235
- [x] ADR-013〜019 を `docs/decisions.md` に記録。逐次表示は未実装（ADR-015、FR-01 からの意図的な逸脱）

### 実機で未検証
- [ ] 貼り付け → 下書き → 「LINEで共有」→ LINE の共有先選択画面。ダイアログの表示順で LINE が確実に開くか（I2: キャンセル役ボタンが外側タップでも発火するか）
- [ ] メモを保存 → 後日チャットで尋ねて答えるか
- Apple ローカルでの複数ターンとツール呼び出し（畳み込みプロンプトは fake でのみ確認、ADR-017）。手順と記録欄は docs/verification/2026-10-19-apple-local-tools.md
  - [ ] 「私の名前はケイタ 覚えておいて」→ 承認シートが出るか
  - [ ] 新しい会話で「私の名前は？」→ 注入されたメモで答えるか
  - [ ] 「ケイタをケイタさんに直して」→ `edit_note` が呼ばれるか、または救済されて承認シートが出るか
- [ ] 機内モード（AT-02 / AT-14）
- [ ] 承認シートが連続して出るか、シートの再表示のちらつき（I1: 下スワイプ後、`onDisappear` の拒否までの間に再提示されないか）
- [ ] 承認シート表示中の停止、および FoundationModels がキャンセルをツール承認待ちへ伝えるか
- [ ] `FMSchemaConverter` が引数なしの `list_notes` スキーマ（空オブジェクト）を受け付けるか
- [ ] CoreData のサンドボックス警告 / 初回起動時のストア作成

### バックログ（Phase 1 で見送った小さな問題）
- `NoteSearch` が `localizedStandardContains`（ロケール依存）に依存。SwiftData 側は `NoteSearch.matches` を再利用する方針
- `ShareFlow`: 文面なしの文言 `共有する文面がありません` が 2 か所に重複。`didOpen` の確認中以外での無視や任意状態からの request/cancel のテストなし
- 初回の承認が同一ツールで並行すると両方出る（`ApprovalBroker` の直列化で緩和済み）。名前キーのストアをリスク判定より先に参照
- `NoteTools`: 件数のみの切り詰めテストなし、`deleteAsksEveryTimeOnBothPaths` が両経路を 1 件に統合、スキーマ形状のアサーションなし
- `ConversationContext`: 後で落とされる先頭のアシスタント文も文字数予算に数える。`ConversationContextTests.swift:155` のコメントが紛らわしい
- `SwiftDataNoteStore`: `createdAt` 同値時の順序が fetch 順に依存。`eraseAll` 失敗の集約が未テスト。不明な `roleRaw` は黙って捨てる。保存失敗時のロールバック（M3）は自動テストなし
- キュー中の承認要求のキャンセル経路が未テスト
- 「全データ削除」が `ModelSettings` をリセットしない（ダイアログは「すべて」と表示）
- `ChatView` の `ForEach` がオフセットをキーにしている
- 承認シートのボタンは `broker.answer`（id 指定でない）。二重タップが次の要求に答える恐れ。`answer(id:_:)` 化が必要
- Apple の畳み込みプロンプトは履歴だけを予算化し、今回のメッセージで 4000 文字を超え得る（文脈超過の文言で対処）
- 「（空の応答）」のプレースホルダ ターンが履歴として再送される

## Phase 2（端末内 MLX 日誌）
設計: `docs/superpowers/specs/2026-10-18-phase2-mlx-journal-design.md` / 計画: `docs/superpowers/plans/2026-10-18-phase2-mlx-journal.md` / 評価: `docs/phase2-mlx-eval.md` / ADR-020〜026
最終 CI: run 39284990942（commit `bd29e5e`）— Core 68 / Runtime 64 / App 112 テスト合格、シミュレータ・実機ビルド成功。

### 実装済み（CI で自動テスト合格）
- [x] Task 1 MLX 依存の固定とリンク（ピン一致 10 件）— `47cd788..172f682`、RED 39125196666 / GREEN 39125512289
- [x] Task 2 日誌ドメイン（`JournalEntry` / `JournalStore` / `JournalNoteStore`）— `..ae1109a`、RED 39126122487 / GREEN 39126567706
- [x] Task 3 検索・要約ロジック（相対日付・検索語・パッカー・`SummaryParser`・`DiskSpaceRule`）— `..14974d6`、RED 39127192201 / GREEN 39127655341
- [x] Task 4 `MLXModelStore` / `MLXRuntime`（単一ロード、ローカルディレクトリ読み込み）— `..14aacaa`、RED 39130119370 / GREEN 39130581076
- [x] Task 5 `SpeechCapture`（SpeechAnalyzer）— `..e408fdc`、GREEN 39136219330
- [x] Task 6 MLX 検証画面 — `4fb8834`、GREEN 39137891881。6b 測定ログ `b265936`（GREEN 39151835083）、6c 開発者モードの Issue 送信 `2d12083`（GREEN 39178311475）、6d 測定サマリー `460cb4a`（GREEN 39250883177）
- [x] Task 7 `JournalAssistant`（要約・2 段階質問）— `8505cb9`、RED 39139629022 / GREEN 39141223599
- [x] Task 8 SwiftData V1→V2 と NoteRecord 移行 — `ed15b33`、RED 39142898098 / GREEN 39144321684
- [x] Task 9 日誌 3 タブ UI・収録→要約→保存・質問 — `02f1eb6`、RED 39268450066 / GREEN 39271832051
- [x] 最終レビュー修正（破棄確認、背景／メモリ解放での生成停止、測定ログ消去、NoteRecord 残骸の削除、文字起こし検索、一昨日、月曜始まり）— `bd29e5e`、RED 39278162447 / GREEN 39284990942
- [x] ADR-020〜026 を `docs/decisions.md` に記録

### 実機で確認済み
- [x] AT-03 非対応端末の理由表示（2026-10-19、iPhone 15、TestFlight ビルド 4）— Apple ローカルの行が無効で「この端末はApple Intelligenceに対応していません」を表示、クラッシュなし
- [x] 音声入力（SpeechTranscriber ja-JP）が iPhone 15 で利用可能（ビルド 5、30 秒で 86 字）
- [x] MLX Qwen2.5-1.5B の要約: 短文 3.0 秒 / 中文 6.0 秒 / 長文 12.0 秒、読み込み後 831 MB、メモリ警告なし（ビルド 5、測定 2）
- [x] V1→V2 のストアがビルド 5 で開けた（暗黙の確認。既存メモありの移行は下記で未検証）

### 実機で未検証
- [ ] 日誌 3 タブ UI
- [ ] 収録 → 自動要約 → 保存
- [ ] 手動の「要約する」
- [ ] 質問: 「先週」／キーワード／ヒット無し（直近 10 件フォールバック表示）
- [ ] 機内モード（AT-02 / AT-14、G4）
- [ ] 要約中・回答中のバックグラウンド（生成が止まるか）
- [ ] 初回の自動読み込み中にバックグラウンド（修正済み・実機未検証）
- [ ] メモリ警告による生成中の停止
- [ ] 破棄確認ダイアログと下スワイプの無効化
- [ ] 既存メモがある状態での実際の NoteRecord 移行
- [ ] GitHub への実送信（トークン権限、private 判定、ラベル 422）
- [ ] 要約本文の品質（短文の見出しが本文の書き出しになりがち）
- [ ] 実機での MLX 読み込みのキャンセル、読み込み済みモデル削除との整合

### バックログ（Phase 2 で見送った小さな問題・新しい順）
- 最終: `RelativeDateRange` にひらがな「おととい」がない
- Task 9: `deleteError` が次の削除成功まで残る／短文でもモデル未選択時に「要約する」節が出る
- Task 6d: 長い状態文が 40 字で切れる／モデル切替で結果が消えない／テストに空タイトル・tok/s なしが無い／行の密度は実機確認
- Task 6b: 音声可否を表示のたびに記録／本文プレビューに改行が入り得る／コピー済みフラグが戻らない／削除失敗でも削除を記録／`.preparing` 中の停止で空結果行／壊れたログ読み込みのテストなし
- Task 6: 停止で生成中の `generate` を止められない／`NetworkCostProbe` の再初期化／読み込み済みモデルの削除がランタイムと未調整／インストールの二重タップ／到達しない `.needsConfirmation` 分岐
- Task 5: `stop()` が `.preparing` 中に無視される／オーディオセッション中断の扱いなし／`AssetInventory.reserve` が要る可能性／`stop()` と `.failed` の狭い競合／古い consume タスクが即再開を中断し得る
- Task 4: 複数シャードの一部だけでも `isDownloaded` が true／失敗・置換された読み込み後に `clearCache` が走らない／テスト内の未 await のキャンセル
- Task 3: `SearchTerms.parse` が末尾 `]` の文章で失敗（安全に代替）／`shouldSummarize` が未トリムの文字数を数える／代替→選択の結合テストなし／パッカーの上限ちょうどのテストなし
- Task 7: `ask()` は回答ストリームを消費する前にモデルを起動する／「先週」テストに検索語代替のパスなし／範囲フィルタが冗長／`all()` は空判定のみ（`recent(limit:1)` が望ましい）／検索語の上限が 5（プロンプト）と 8（パーサ）で不一致
- Task 8: 移行エラーのログが debug レベル／ストアのインスタンス間で sequence が重複し得る
- Task 2: `JournalNoteStore` の delete / deleteAll が actor 跨ぎで非原子的／射影はタイトルを付けない
- Task 1: `ios-ci.yml` の実機ビルド手順が 1 行にまとめられている（見た目のみ）
- 保留（修正中）: 日誌の初回自動読み込み中のバックグラウンド（上記の未検証項目）
- 保留: 測定ログは「全データ削除」で消えるが、バックアップ除外の実機確認なし

## モデル階層とダウンロードモデルのチャット（ADR-031）
計画: `docs/superpowers/plans/2026-10-20-model-hierarchy-mlx-chat.md`

### 実機で未検証（iPhone 15）
- [ ] 設定の階層（クラウド／ローカル: Apple・ダウンロードモデル）の表示と選択、Apple 不可時の無効表示
- [ ] 既定モデルの移行（キー無し→ダウンロードモデル、キー有り→Claude のまま）
- [ ] Qwen2.5 でのチャット往復（逐次表示、「モデルを読み込み中…」）と機内モードでの往復
- [ ] 停止・バックグラウンド・メモリ解放で途中の返答が保存されないこと
- [ ] 未ダウンロード時の理由表示と「設定でダウンロードする」リンク
- [ ] ダウンロード確認ダイアログがアプリ直下の 1 か所から、設定・モデル管理画面の上に表示されること
- [ ] キーボードの「完了」とスクロールでの閉じ
- [ ] 日誌タブ: Apple 選択（iPhone 15 では不可）で「Apple は使えないため、ダウンロードモデルを使います」が出て、ダウンロードモデルで要約・質問できる（ADR-032）
- [ ] 日誌タブの Apple 経路（要約・「日誌に聞く」、1500 字が文脈に収まるか）— Apple Intelligence 対応端末が必要

### バックログ
- ダウンロード後も「設定でダウンロードする」リンクが次の送信まで残る
- 1 回の返答中にメモリ解放→再読み込みされた場合は検出しない
- `ModelSettings` の移行でキー読み出し失敗時のログなし（次回起動で再試行）

## 会議モード（リアルタイム文字起こし + 随時要点、ADR-033/034）
設計: `docs/superpowers/specs/2026-10-19-meeting-mode-design.md` / 計画: `docs/superpowers/plans/2026-10-19-meeting-mode.md`

### 実装済み（CI で自動テスト合格）
- Core: `TranscriptSegment`、`MeetingTranscriptFormatter`（`[mm:ss]`／`h:mm:ss`）、`MeetingNotesPolicy`（300 文字・60 秒）、`MeetingTitle`
- Runtime: `JournalAssisting.updateMeetingNotes(previous:newText:)` と `JournalPrompts.meetingNotes*`（3 見出し固定）
- App: `TranscriptSource` / `TranscriptEvent`、`SpeechCapture` の確定セグメントのイベントストリーム、割り込み検知と `.shouldResume` での自動再開、共有 `AVAudioSession` の参照カウント解放（日誌の音声入力が会議を切らない）、`MeetingSession`（要点はモデルの文脈予算 1500/3000 字で分割更新、3 見出し欠けの出力は破棄、終了時は停止が確定した最後の発言まで取り込む）、「会議」タブ（`MeetingView`）、`UIBackgroundModes: audio`

### 実機で未検証（iPhone 15）
- [ ] ロック中・ポケット内で文字起こしが続くこと（バックグラウンド audio）
- [ ] 電話割り込み → 通話終了で自動再開（`.shouldResume`）、来なければ「再開」で続きが録れること
- [ ] 会議中に日誌タブで音声入力しても会議の録音が切れないこと（同じ `AVAudioSession` を共有）
- [ ] 1 時間連続（SpeechAnalyzer のメモリ・精度、端末の発熱）
- [ ] 要点の品質（3 見出し固定を 1.5B / Apple が守るか）、300 文字・60 秒の閾値の体感
- [ ] 前面復帰で未反映分が 1 回で追いつくこと、更新中の「停止」
- [ ] 録音中のモデル読み込みでメモリ警告が出ないこと（音声 + MLX の同居）
- [ ] 終了 → 日誌に「会議 M/d HH:mm」で保存され、「聞く」から検索できること
- [ ] `SpeechTranscriber.Result.range` の秒が録音開始基準で取れること（取れなければ受信時刻で代替している）

### バックログ（初版で見送り）
- イヤホン抜き差し（route change）
- 終了時に要点更新が走っている間に届いた発言は要点に入らない（全文には入る。更新は終了時に最大 1 回）
- 次の会議で設定変更や権限付与を反映するには画面の再表示が必要な場合がある（`refreshAvailability` は表示時のみ）
- 60 秒間隔は更新開始時刻基準（更新が 60 秒以上かかると連続実行になりうる）
- 保存後の「日誌タブへ」導線は未実装（ラベル表示のみ）
- ユーザーが上にスクロール中の自動追従の抑止（初版は常に末尾へ）
- 要点テンプレートの選択、同時翻訳（次ステップ）

## 二言語ゲート（段階 A、ADR-035）
計画: `docs/superpowers/plans/2026-10-24-bilingual-gate.md` / 記入: `docs/bilingual-eval.md`

### 実装済み（CI で自動テスト合格）
- Core: `LanguageArbiter`（保留 1.5 秒・重なりで 1 組・遅着は破棄・雑音除去）、`ConfidenceMath`、`ScriptGuess`、`BilingualRunStats`（結果 3 行）、`Translating`
- App: `SpeechCapture(locales: [ja_JP, en_US])`（1 本のマイクを 2 つの analyzer へ、信頼度付き `.candidate`）、英語の可否理由 2 件、`AppleTranslator`、検証画面の「二言語」「翻訳」節

### 実機で未検証（iPhone 15）
- [ ] 英語の音声データの導入と 2 系統同時認識が動くこと（`transcriptionConfidence` が実際に付くか）
- [ ] 日本語テスト・英語テストの判定一致と信頼度の分かれ方
- [ ] 遅延・最小空きメモリ・発熱
- [ ] 翻訳データの同意シート（方向ごと）と翻訳テストの所要秒

### バックログ（段階 A で見送り、レビューの Minor）
- 片系統の信頼度が nil のときは 0.5 扱いで比較（計画では文字種で決める案だった）
- 雑音と判定した範囲に遅れて届いた確かな候補も「遅着」で捨てる。結果行に雑音・遅着の件数が出ない
- 停止時、英語側の最後の候補は日本語側の終了処理のあとに届くため遅延が大きく出る
- 翻訳の各方向 1 文目にセッション作成・読み込み時間が入り、平均を押し上げる


## 第2段階: 端末内モデルを Foundation Models へ（ADR-036/037）
設計: docs/superpowers/specs/2026-10-23-stage2-fm-harness-design.md / 計画: docs/superpowers/plans/2026-10-23-stage2-fm-harness.md

### 実装済み（CI で自動テスト合格）
- [x] AgentRunKit フォーク（MLX なし）＋mlx-swift-lm 3.32.3、pin は `App/Package.resolved`
- [x] 日誌・会議・検証画面は `FoundationModelsTextClient`、MLX は `MLXLanguageModel`（ローカルディレクトリのみ）
- [x] 端末内チャットは両モデル共通: 毎ターン新しいセッション、greedy、ユーザー発言だけ畳み込み、メモツール 5 種（承認付き）、救済と「メモ非対応」表示

### 実機で未検証（手順: docs/verification/2026-10-24-stage2-on-device-tools.md）
- [ ] 更新前にダウンロード済みのモデルが再ダウンロードなしで読み込める
- [ ] iPhone 15（Qwen2.5 1.5B）で 1・2 ターン目とも承認シートから保存できる
- [ ] iPhone 18,5（Apple）で保存できる／呼べないときに救済か非対応表示が出る
- [ ] 承認待ちで停止すると何も保存されない
- [ ] 日誌の要約・日誌に聞く・会議の要点が更新前と同等に動く
- [ ] 機内モードで MLX を読み込める
- [ ] Qwen3-4B-Instruct-2507（4bit、約 2.28 GB）のダウンロード・読み込み・要約・メモ保存を iPhone 15 で測る（`docs/phase2-mlx-eval.md` 測定 3、ADR-042）

## 二言語会議（段階 B、ADR-038）
計画: `docs/superpowers/plans/2026-10-24-bilingual-meeting.md`

### 実機で未検証（iPhone 15）
- [ ] 会議タブの「二言語」ON で、日本語と英語の発言がそれぞれの列に原文として出ること
- [ ] 日本語の発言に英訳、英語の発言に和訳が付くこと（翻訳データの同意シートが会議タブから出ること）
- [ ] 判定の遅れ（約 1.5〜2 秒）が会話の邪魔にならないか
- [ ] ロック中の二言語認識と、前面復帰での翻訳の再試行
- [ ] 1 時間の二言語会議でのメモリ・発熱（2 系統 + 翻訳 + 要点モデル）
- [ ] 二言語 OFF に戻したとき、従来の会議モードと同じ動きであること

### バックログ（段階 B で見送り、レビューの Minor）
- トグル直後、英語の音声データの確認が終わるまで「会議を開始」が押せてしまう（押すと開始失敗）
- 開始処理の途中（翻訳データの確認中）にトグルを切り替えられる
- ロック中の翻訳失敗でも再試行回数（最大 3 回）を消費する
- 空の訳は失敗回数に数えず、前面復帰のたびに再試行される

## 会議の言語選択と中国語（ADR-039）
計画: `docs/superpowers/plans/2026-10-24-meeting-language-pairs.md`

### 実機で未検証（iPhone 15）
- [ ] 「言語 1」「言語 2」の選択と、旧「二言語」ON からの移行（言語 2 = English）
- [ ] 中文の音声データ・翻訳データ（日↔中、英↔中）の入手が会議タブからできる
- [ ] 日本語・中文で、日本語と中国語の発言がそれぞれの列に正しく分かれる（漢字の多い日本語が中国語に取られないか）
- [ ] English・中文の会議で、要点が日本語で書かれる
- [ ] English だけの会議（言語 2 = なし）

## 翻訳エンジンの選択と PLaMo 3 Translate（ADR-050、ランタイムは ADR-051 で統合）

### 実機で未検証（iPhone 15）
- [ ] 設定「翻訳エンジン」で Apple / PLaMo を切り替えると会議タブの翻訳表示が変わり、PLaMo のまま（モデル未ダウンロードで）二言語会議を開始すると翻訳なしで会議が進む（Apple へ黙って切り替わらない）こと
- [ ] PLaMo モデル（約 573 MB）のダウンロード確認ダイアログ（サイズ・ライセンス・モバイル通信の注意）、ダウンロードの完走と「ダウンロード済み」表示、中断と削除 — **2026-11-11 ビルド 30 で実機失敗を確認**（100% 到達後に失敗表示。原因は downloadSnapshot がキャッシュなしで必ず throw すること＋glob が全量子化 2.02 GB にマッチしていたこと。ADR-052 で修正。修正版での再確認待ち）
- [ ] モデル導入後、PLaMo を選んだ二言語会議で実際に翻訳が付き、検証画面の「翻訳テスト」で PLaMo の行に訳文と所要時間が出ること（ADR-051。iOS 側の訳文が VM の llama.cpp 実績と一致するかもここで確認）

## 会議: ロック中の録音の修正・タイトル自動生成（2026-10-24）
- 修正: `UIBackgroundModes=audio` が `INFOPLIST_KEY_` の設定値では Info.plist に入っていなかった（診断 CI run 40079759531）。XcodeGen の `info` で `App/PocketAgent-Info.plist` に書き、`ci/check-info-plist.sh` がビルド後に確認する。
- 追加: 会議を保存するとき、端末内モデルが 15 文字以内の見出しを付ける（失敗・モデルなし・20 秒超は「会議 M/d HH:mm」）。

### 実機で未検証（iPhone 15）
- [ ] ロック中・スリープ中も文字起こしが続くこと（修正後のビルドで）
- [ ] 保存した会議の見出しが内容に合っていること
- [ ] 記録の編集、辞書、会議の途中保存（ADR-068）: 会議の途中でアプリを強制終了しても、起動し直すと「（途中まで）」の記録が残っていること。その記録の誤字を直して「辞書に覚える」を押し、次の録音で直ること。手順: docs/verification/2026-10-26-record-tab-unification.md の 8
- [ ] 会議の文字起こし精度が日誌より悪い件: 机に置いた距離と、音声セッションの測定モード（雑音除去なし）が原因候補。同じ文章を同じ距離で日誌と会議で読み比べて切り分ける


## 文字起こし精度チェックの自動化（ADR-044）
設計: docs/superpowers/specs/2026-11-04-transcription-auto-check-design.md / 計画: docs/superpowers/plans/2026-11-04-transcription-auto-check.md

### 実装済み（CI で自動テスト合格）
- [x] 固定文 A〜C の合成音声（VOICEVOX）の base64 同梱と、実行時の WAV 復元
- [x] ファイルのバッファを日誌経路と同一設定の SpeechAnalyzer へ投入する自動チェックと、`src=synth` 付きの cer.journal 行

### 実機で確認済み
- [x] 自動チェックで A〜C の CER と認識テキストが出ること — 2026-11-04、iPhone 15 / iOS 27、TestFlight build 24（Codemagic #22、main e4f9e99）。A 20.55% / B 2.63% / C 9.88%（初回の自動チェックベースライン。A の高値は数字の表記ゆれが大半。読み解きは docs/verification/2026-11-03-transcription-accuracy-baseline.md の「自動チェックの記録」）

### 実機で未検証（iPhone 15、手順: docs/verification/2026-11-04-transcription-auto-check.md）
- [ ] 測定ログに `src=synth` 付きの行が残り、本文が含まれないこと
- [ ] 機内モードで完走すること／認識資産が未導入のときの導入またはエラー表示
- [ ] 手動の読み上げチェックが従来どおり動き、ログ行に印が付かないこと（画面の CER と tools/cer.py の一致確認を含む）— 2026-11-04 時点で未実施。自動チェックを主手順にする方針のため後回しで、実声ベースライン（docs/verification/2026-11-03-transcription-accuracy-baseline.md の実声手順）も未実施のまま


## 専門用語対策 実験1: 代替候補の選び直し（ADR-047）
設計: docs/superpowers/specs/2026-11-04-term-accuracy-design.md / 計画: docs/superpowers/plans/2026-11-04-term-accuracy.md

### 実装済み（CI で自動テスト合格）
- [x] Core の用語リスト（`TranscriptionTerms`: 対象 4 語＋周辺語、用語エラー数）と候補の選び直し（`AlternativeSelector`: 用語の増加がある候補だけを編集距離で選ぶ）
- [x] 合成オプションの共有ビルダー（`ProgressiveTranscriber`）と自動チェックの実験スイッチ（ON/OFF 比較、用語エラー数・候補ヒット数の表示、両条件の cer.journal 行。ON は `alt=on termerrors=<n>` 付き）

### 実機で確認済み
- [x] 実験スイッチ ON で自動チェックを実行し、C の CER と用語エラー数、A・B の退行、候補ヒット数を確認する（計画 Task 4 の測定と採用判定）— 2026-11-05、iPhone 15、TestFlight build（main 5216912、Codemagic build 6aebb41a）。A: CER OFF 2.44% / ON 2.44%、用語エラー 0 → 0、候補ヒット 0。B: 0.00% / 0.00%、0 → 0、0。C: 8.64% / 8.64%、4 → 4、0。候補に対象用語が 1 件も無く「不発」のため実験 1 は不採用（ライブ経路への組み込みはしない）。ON/OFF の所要時間差は今回の報告に含まれず未記録

### 実機で未検証（iPhone 15）
- [ ] 代替候補が final 結果に実際に付くこと（件数の上限を含む）と、合成オプションでも言語資産の追加導入が要らないこと — 2026-11-05 の測定では候補ヒット 0 件で、候補リスト自体が空だったのか用語を含まなかったのかは画面表示からは判別できなかった。実験 1 の不採用に伴い保留（再開する場合に必要）


## 専門用語対策 実験2: 用語辞書の後処理（ADR-047）
設計: docs/superpowers/specs/2026-11-04-term-accuracy-design.md / 計画: docs/superpowers/plans/2026-11-04-term-accuracy.md

### 実装済み（CI で自動テスト合格）
- [x] Core の用語辞書（`TermCorrector`: 無条件ペア 2 件＋文脈条件ペア 2 件、ペア単位 ON/OFF、発動件数のみを返す）
- [x] 自動チェックの実験 2 スイッチ（`TranscriptionExperiment.evaluateDictionary`。ON/OFF の CER・用語エラー数・辞書発動回数の表示、両条件の cer.journal 行。ON は `dict=on termerrors=<n> corrections=<n>` 付き）
- [x] 本採用: 単言語ライブ経路の確定テキストへの常時適用（PR #12、`SpeechCapture.correctFinalText` を確定結果ごとに適用し volatile は素通し。発動件数は件数のみ保持 — ADR-026）と、検証画面の辞書スイッチの役割変更（既定 ON = 実経路と同一構成、OFF で生の認識を測定可能に維持。ジャーナル形式は不変。30 秒テストのログ行に実経路の発動件数を追加）— App `LiveTermCorrectionTests`（C 相当の誤文の補正、A・B と正当な「企画」文脈で無変更）。RED: run 42049556248（一時 PR #13 で再確認。PR #12 の初回 run 42042582698 は concurrency でテスト前にキャンセル）、GREEN: run 42044719928（PR #12）
- [x] 二言語経路への適用（ADR-048）: `MeetingSession.accept(_:)` のセグメント生成時点で、受理された日本語候補にだけ言語判定の後に適用する（判定は生テキストのまま、英語・中国語レーンと laneVolatile は素通し、検証画面の二言語ゲートは測定用のため対象外）— App `BilingualTermCorrectionTests`（C 相当の誤文の補正、翻訳入力が補正済みであること、英語レーン・中国語レーン・正当な「企画」・却下された候補・暫定表示が無変更）。RED / GREEN の run は ADR-048 に記録

### 実機で確認済み
- [x] 実験 2 スイッチ ON で自動チェックを実行し、採用判定する（計画 Task 7）— 2026-11-05、iPhone 15、TestFlight build #24（main 891601d、Codemagic build 6aec8758ab17f8deb7530e97）。A: CER OFF 2.44% / ON 2.44%、用語エラー 0 → 0、辞書発動 0。B: 0.00% / 0.00%、0 → 0、0。C: CER ON 0.00%、補正後のテキストの写しで 4 件の誤り（路行装置・ぶどまり・先幅・企画）がすべて直っていることを目視確認（用語エラー 4 → 0）。C の OFF 側数値と発動件数は今回の画面に写っておらず未記録（辞書なし C の同条件の参照値は実験 1 測定の 8.64%）。採用基準をすべて満たし**採用**

### 実機で未検証（iPhone 15）
- [ ] 本採用後の実経路で、手動チェック（実声）の C を 1 回測り、実声で退行が無いことを確認する
- [ ] 実経路（日誌の音声入力・単言語会議）で辞書が発動すること（固定文 C 相当を話し、確定テキストの用語が補正されていることを目視する。件数を出していた 30 秒テストは ADR-065 で外した）
- [ ] 二言語会議で日本語の専門用語が補正されること（ADR-048 の適用後）: 二言語（日本語＋英語）会議を開き、固定文 C 相当を日本語で話してセグメントが補正済み（露光装置・歩留まり・線幅・規格）で出ること、英語の発話が無変更で出ること、翻訳が補正済みテキストから作られることを目視する

## 検証文の実験系列 E（ADR-049）
根拠: docs/improvement-analysis-2026-11-09.md 候補 2 / 記録: docs/verification/2026-11-03-transcription-accuracy-baseline.md の実験系列 E の節

### 実装済み（CI で自動テスト合格）
- [x] Core の実験系列 E（`ExperimentPassage` E1〜E5: 未見の専門用語文 2、罠の文 1、約 300 字の日常文 1、固有名詞・カタカナ文 1）。文面は 2026-11-09 に凍結し、以後の辞書変更では変えない（辞書変更後は E の発動件数と CER を見るだけ）— Core `ExperimentPassageTests`（対象 4 語と漢数字、E3 が `TermCorrector` で発動 0・無変更、E4 の長さと用語不在、E5 のカタカナ量）
- [x] E 系列の合成音声（VOICEVOX、ADR-044 と同じ手順）の base64 同梱と、検証画面の「実験系列 E を実行」（文ごとの CER・辞書 OFF/ON・用語エラー数・辞書発動件数の表示、E3 は発動時に警告色、測定ログは `cer.journal passage=E1 … src=synth` の行で A〜C と混ぜない）— App `ExperimentCheckTests`（ジャーナル行の形式、E1 の誤認識文の完全復元、E3〜E5 で発動 0）と `TranscriptionAutoCheckTests` の E 系列の音声テスト

### 実機で未検証（iPhone 15、手順: docs/verification/2026-11-03-transcription-accuracy-baseline.md の実験系列 E の手順）
- [ ] 実験系列 E の初回測定: 検証画面で E を実行し、E1〜E5 の CER（辞書 ON/OFF）・用語エラー数・辞書発動件数をベースライン文書の実験系列 E の記録表に書く。E3 は発動 0 が合格条件

## Gemma 4 E2B + Irodori TTS v5（ADR-057 / ADR-060 / ADR-062 / ADR-063 / ADR-064）

### 実機で未検証（iPhone 17e / iPhone 15）
- [ ] 話し始めるまでの待ち時間（ADR-064）。段階実行で「最初の再生開始まで」と、内訳の「生成完了まで」「Irodori 初回ロード」「最初の文の合成」を記録し、待ち時間が会話として我慢できるかを判定する。比較の基準は build 36 の iPhone 17e で 13.830 秒。再生中に次の文の合成が進むことと、その間の「停止」で再生も合成も止まることも、同じ実行で確認する。 [実機検証手順](verification/2026-12-13-gemma-irodori-voice-check.md)
- [ ] 段階実行での Gemma 解放後の読み上げ、同時常駐での生成と合成・再生の重なり、本線 MLX のロード・解放完了を待つ開始判定、モード別の速度・メモリ、警告時の継続・停止記録を佐事の 1 回分の確認にまとめる。 [実機検証手順](verification/2026-12-13-gemma-irodori-voice-check.md)
- [ ] Gemma のロード失敗の修正確認（ADR-062）。build 33 の段階実行は「実行に失敗しました」で止まり（2026-12-25）、build 34 では Gemma ロードの `UpdateError.keyNotFound` と表示された。原因は取得元の重みの配置で、build 33 も同じ原因だったかは記録がなく断定できない。取得元を替えたビルドで Gemma を 1 回ダウンロードし直し、段階実行が Gemma のロードを通過するかを同じ手順書に沿って記録する。
- [ ] FR-15 の回線切断後の表示、再開、取得完了を同じ実機確認で記録する。 [再開の確認手順](verification/2026-12-13-gemma-irodori-voice-check.md#ダウンロードの再開fr-15)
- [ ] Gemma と Irodori の取得中に画面を消してロックし、復帰後にエラー表示が出ず、取得が続くか「再開」で完了できることを同じ実機確認で記録する（ADR-063）。 [画面ロックの確認手順](verification/2026-12-13-gemma-irodori-voice-check.md#画面ロック後の継続と再開fr-15)

## chibi-tts（ADR-058、検証画面への接続まで）

### 実装済み・CI 未検証（枝 feat/chibi-tts）
- [~] chibi.xcframework のリンク、前処理（frontend.js）の Swift 移植と上流 layer1.json での照合、C ABI ラッパ、照合つきダウンロード、検証画面での音声エンジン選択。合成そのものはモデルが要るため CI では確かめない

### 実機で未検証（iPhone 17e / iPhone 15）
- [ ] 速度: 文ごとの RTF と初回再生開始までを、同じ条件の Irodori と並べて記録する。 [実機検証手順](verification/2026-12-27-chibi-tts-check.md)
- [ ] メモリ: chibi ロード前後の可用メモリと、合成中の可用メモリ最小観測値を記録する
- [ ] 声: yamato と mio の聞き取りやすさ、読めずにスキップした文の件数を記録する

## chibi-tts の既定化、最初の文からの読み上げ、使っていないモデルの自動削除（ADR-066）

### 実装済み・CI 未検証（枝 feat/chibi-default-streaming）
- [~] 既定の音声エンジンを chibi-tts に変更し、生成中に最初の文から合成・再生する（同時常駐）。Irodori は選択肢として残し、段階実行のまま
- [~] 使っていないモデルの 1 回だけの自動削除と、容量画面・測定ログへの記録

### 実機で確認済み
- [x] 変更前の基準値: ビルド 39、iPhone 17e、chibi-tts で最初の再生開始まで 2.153 秒（生成完了まで 1.799 秒）。声は所有者が「全然良かった」と判定（2026-12-27）

### 実機で未検証（iPhone 17e / iPhone 15、1 回にまとめる。 [実機検証手順](verification/2026-12-27-chibi-tts-check.md)）
- [ ] 最初の再生開始までの秒数。既定のまま開始し、「最初の文の確定まで」「最初の文の合成」「生成完了まで」と並べて記録する。比較の基準はビルド 39 の 2.153 秒
- [ ] 文のつなぎ目で音声が途切れないか。最初の文の読点での切れ目と、再生が生成に追いついたときの間も聞く
- [ ] 生成と再生が重なっている間の「停止」で、生成も声も止まること。同時常駐での可用メモリの最小観測値（chibi の見積もり 64 MiB は仮値）
- [ ] アップデート後の初回起動で使っていないモデルが消え、容量画面に空いた容量と内訳が出ること。使っているモデルが残り、次の起動では何も消えないこと

## チャットと日誌の読み上げ（ADR-067）

### 実装済み・CI 未検証
- [~] チャットの返答の自動読み上げと停止、過去の返答と日誌の要約の読み上げボタン、設定（オン・オフ、声）、声のモデルの取得画面へのリンク

### 実機で未検証（上の chibi-tts の確認と同じ回で見る）
- [ ] 消音時は自動再生だけが無音で、アプリのロック時は読み上げが止まるか（ADR-071）。チャットで返答が声で返るか、止められるか、うるさくないか（日誌の要約の読み上げを含む）。 [実機検証手順](verification/2026-12-27-chibi-tts-check.md#チャットと日誌の読み上げadr-067)

## 設定・検証の整理とモデル容量の一覧（ADR-065）

### 実機で未検証（上の Gemma + Irodori の確認と同じ回で見る）
- [ ] アプリのロックと Claude への切り替え確認（ADR-069）: 起動時と復帰時に Face ID かパスコードで開き、アプリ切り替え画面に中身が写らず、ロック中も会議の録音だけは続くこと。手順: docs/verification/2026-12-28-app-lock.md
- [ ] 設定の 1 画面化と最初の録音の準備（ADR-070）: 設定が 5 行で 1 画面に収まり、検証の入口が開発者モードのときだけ出ること。音声認識データがない言語で「ダウンロードして会議を始める」を 1 回押すと、進み具合が出て、そのまま会議が始まること。手順: docs/verification/2026-12-28-settings-and-first-recording.md
- [ ] 設定の「モデル」にある「モデル容量・管理」に合計が出て、画面の各モデルの容量と空き容量が iOS の「iPhoneストレージ」と大きくずれないこと。不要なモデルを 1 つ削除し、合計が減って「未ダウンロード」に戻ること
