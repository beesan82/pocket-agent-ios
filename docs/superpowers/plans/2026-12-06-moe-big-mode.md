# 計画: ストリーミング MoE の大物モード（D × B、ADR-055）

設計: `docs/superpowers/specs/2026-12-06-moe-big-mode-design.md`

## 進め方の決まり

- 段階ごとに作業枝を切り、PR にする（作業枝の名前は `feat/moe-big-mode-<段階>` を目安にする）。段階の途中で RED（失敗する）コミットを作るのは作業枝の中だけで、main には push しない（AGENTS.md）。PR の CI が全ステップ成功してから main へマージする。
- 各段階は TDD で進める。先に失敗するテストを書いて作業枝で CI の失敗を確かめ（RED）、実装して全ステップ成功を確かめる（GREEN）。RED と GREEN の run 番号は ADR-055 の検証欄に追記する。
- Core のテストだけで RED を確かめられる段階は、`gh workflow run ios-ci.yml --ref <作業枝> -f packages_only=true` で短く回す。
- 所有者の作業が要るのは 2 か所だけである。段階 2 の `ios-ci.yml` の変更（GitHub Web UI）と、段階 6 の entitlement の確認（Apple Developer の画面と実機確認）。どちらも段階の中で、何の前に要るかを書いた。
- 段階 1 と段階 3a は dmeng の XCFramework に依存しないので、段階 2 で所有者の作業を待つ間も進めてよい。依存は「0 → 1」「2 → 3b」「1, 3 → 4」「4 → 5」「全部 → 6」である。
- 実機の確認は段階 6 の 1 回だけにする（要件 0.4）。途中の段階で実機の宿題を作らない。

## 段階 0: SwiftletCore 依存を外す

- 目的: A（Swiftlet）を採らないので、S1 で組み込み確認のためだけに足した依存を外す（ADR-055）。swift-nio などサーバ用の推移的依存も解決グラフから消える。
- 変更ファイル: `project.yml`（`packages.Swiftlet` とアプリターゲットの `SwiftletCore` 依存、コメント）、`App/Package.resolved`（Swiftlet 本体と、Swiftlet のためだけに増えたピン swift-nio / swift-atomics / swift-system。S1 の時点で他の依存が同じピンを要していないかを確かめてから消す）。
- テスト: 新しいテストは無い。アプリのコードは SwiftletCore を呼んでいない（スパイク結果 S1）ので、外してもコンパイルが通ることと、パッケージ解決の版ずれ検査（`Resolve packages` ステップ）が通ることを確かめる。
- CI での確認: PR の CI 全ステップ成功。特に `Resolve packages` の「pins match」の件数が S1 の 17 から減っていること。
- [ ] Task 0-1: 依存とピンを外し、PR の CI で GREEN を確かめてマージする。

## 段階 1: モデル定義とストア（エンジン不要）

- 目的: 大物モードのモデルを別型で定義し、DL・照合・削除の状態を持つストアを作る。エンジンは使わない。
- 先に確定すること（コードの前）: phone-small の Hugging Face リポジトリ ID と revision（コミット SHA）、マニフェストのファイル名と形式、トークナイザ類が含まれるか、重みのライセンス名、採用版 swift-huggingface 0.13.0 の `downloadFile` がファイル内レジュームを持つか。確定した値を設計書 3 章と ADR-055 に追記する。確定できない値があれば、この段階を始めずに所有者に報告する。
- 変更ファイル:
  - 追加: `App/PocketAgent/BigMode/BigModel.swift`（`BigModel` の定義と phone-small の定数。合計 20,352,447,020 バイト）、`App/PocketAgent/BigMode/BigModelStore.swift`（`BigModelStore`、`HubBigModelDownloader`、取得器のプロトコル）。上流のマニフェスト形式が `ManifestModelVerifier` の形と違う場合は、変換関数を `ManifestModelVerifier.swift` の隣に足す。
  - 変更: `MLXModelStore` と `PlamoModelStore` に「大物モードの DL 中は始めない」条件を 1 つずつ足す。`PocketAgentApp` はこの段階ではストアを作らない（UI がまだ無いため。段階 5 で作る）。
- 先に書く失敗テスト: `App/PocketAgentTests/BigModelStoreTests.swift`（偽の取得器と一時ディレクトリで書く。ネットワークには触れない）。
  - 空き容量 30,528,670,530 バイト未満で `refusedDiskSpace(requiredBytes: 30_528_670_530)`、ちょうどで開始できる。
  - 高価なネットワークで `needsConfirmation`、確認後に開始。
  - 自身の DL 中は `busy`。MLX または PLaMo のストアが DL 中でも `busy`。大物モードの DL 中は MLX と PLaMo のストアが `busy` を返す。
  - 取得成功 → `verifying` → 照合成功で `downloaded`、照合の印が書かれる。
  - 照合で欠落・サイズ違い・ハッシュ違いが 1 つでもあれば `failed`、印は書かれない。
  - キャンセル → `notDownloaded`、書き込み中のタスクが終わるまで `busy`。
  - 削除でモデルディレクトリごと消え、`.dmeng/` も消える。DL 中の削除は終了後に実行される。
  - 再試行で、マニフェストどおりのサイズのファイルは取り直さず、サイズ違いのファイルは消す。
  - 起動時の `refresh()` は、印とサイズが合えば `downloaded`、印が無い・マニフェストと合わない・サイズが違えば `notDownloaded`（ハッシュは計算しない）。
  - 保存先が `Application Support/Models/models/<リポジトリ ID>` で、DL 開始時にバックアップ除外が付く。
  - `HubBigModelDownloader` のファイル選択が `globs + streamingGlobs` を使う（`*.md` / `*.zip` を選ばない）。既存の `HubModelDownloader.selectFiles(_:)` は変わらない。
  - シミュレータでは取得を拒否する。
  - 失敗の文言にファイルパスやマニフェストの中身が入らない。
- CI での確認: RED はアプリ単体テストのステップだけが失敗すること（テストのみのコミット）。GREEN は全ステップ成功。
- [x] Task 1-1: 上の値を確定して設計書と ADR-055 に追記する。
- [x] Task 1-2（RED）: `BigModelStoreTests` を作業枝に push し、アプリ単体テストの失敗を確かめる。
- [x] Task 1-3（GREEN）: `BigModel` / `BigModelStore` / `HubBigModelDownloader` を実装し、全ステップ成功を確かめてマージする。

## 段階 2: dmeng の XCFramework と CI への組み込み（所有者作業を含む）

- 目的: dmeng をピン留めしてビルドし、アプリにリンクする。リンクが成り立つことを CI で確かめる。
- 先に確定すること: dmeng の上流リポジトリの URL とピンにするコミット SHA（タグがあればタグの指すコミット）、CMake の成果物の形（静的ライブラリの本数、Metal シェーダが別ファイルか）、上流の CMake オプション名（`DM_METAL` の指定方法）。設計書 1 章に追記する。
- 変更ファイル:
  - 追加: `ci/build-dmeng-xcframework.sh`（設計書 1 章の役割。冪等、スタンプ `Vendor/.dmeng-xcframework-version`、device / simulator の 2 スライス、通信 API の grep）、`App/PocketAgent/BigMode/DmengKit/Dmeng.swift`（ピン留めコミットから写す。全体を `#if canImport(dmeng)` で囲む。MIT の表示を残す）、`App/PocketAgent/BigMode/DmengKit/README.md`（写した元のコミットと、直した差分）、`App/PocketAgentTests/DmengLinkTests.swift`。
  - 変更: `codemagic.yaml`（`cache_paths` とビルドステップ）、`.gitignore`（`.dmeng-build/` と `Vendor/dmeng.xcframework` が無ければ足す）、`project.yml`（`framework: Vendor/dmeng.xcframework`。リンクの追加設定は CI の結果で確定）。
  - 所有者が Web UI で変更: `.github/workflows/ios-ci.yml`（設計書 2 章の差分。`timeout-minutes` を 90 に、dmeng のキャッシュ復元とビルドの 2 ステップ）。
- 順序（設計書 2 章「適用する枝とタイミング」）:
  1. エージェントが作業枝にスクリプトと `codemagic.yaml` の変更を push する。どこからも呼ばれないので CI はグリーンのまま。
  2. **所有者作業（手順 3 の前に必要）**: 所有者が同じ作業枝に、設計書 2 章の差分を GitHub の Web UI でコミットする。PR の CI でスクリプトが初めて走る。失敗したらエージェントが作業枝でスクリプトを直す（main には影響しない）。
  3. スクリプトがグリーンになったら、エージェントが `project.yml` のリンク、`Dmeng.swift`、`DmengLinkTests` を push する。
  4. PR の CI が全ステップ成功したら main へマージする。
- 先に書く失敗テスト: `DmengLinkTests`（手順 3 で push する。リンク前は `import dmeng` が解決できずテストターゲットのコンパイルが失敗するので、これが RED になる）。
  - C API の関数が呼べること。引数なしで呼べる関数（版の取得など）が `dmeng_c.h` にあればそれを呼んで結果が空でないことを確かめ、無ければ存在しないディレクトリでモデルを開いてエラーが返ることを確かめる。どちらにするかは `dmeng_c.h` を読んで決める（推測で書かない）。
- CI での確認: 手順 2 の run で `Build dmeng.xcframework` ステップが成功し、所要時間を記録する。手順 3 の run でシミュレータ・実機の両ビルドとアプリ単体テストが成功する。2 回目以降の run でキャッシュが当たり、ビルドステップが「already present」で終わる。Codemagic のビルドはこの段階では起動しない（段階 6 でまとめて確かめる）。
- [x] Task 2-1: ピンと CMake の成果物の形を確定して設計書に追記する。（2026-12-07 完了。ピン `c391baa73a53d4b26df27a213e616c9d029dcf3d` と CMake の成果物の形（静的ライブラリ 4 本、metallib なし）を確定し、設計書 1 章「段階 2 で確定した値」に追記した。）
- [x] Task 2-2: スクリプトと `codemagic.yaml` の変更を作業枝に push する（CI はグリーンのまま）。（2026-12-07 完了。PR #28（作業枝 feat/moe-big-mode-stage2）。CI run 47833541749 で全ステップ成功（build-and-test、success）。スクリプトはまだどこからも呼ばれていない。）
- [x] Task 2-3（所有者）: 作業枝に `ios-ci.yml` の差分を Web UI でコミットしてもらう。エージェントは差分（設計書 2 章）をそのまま渡す。（2026-12-20 完了。所有者が作業枝 feat/moe-big-mode-stage2 に `ios-ci.yml` の差分を適用した。）
- [x] Task 2-4: スクリプトが CI で成功するまで作業枝で直す。初回ビルドの所要時間を ADR-055 に記録する。（2026-12-20 完了。dmeng ビルド初回 run 50584533538 で成功し、ビルド所要 91 秒、修正は不要だった。）
- [x] Task 2-5（RED → GREEN）: `DmengLinkTests` を先に push してリンク前の失敗を確かめてから、`project.yml` のリンクと `Dmeng.swift` を push し、全ステップ成功を確かめてマージする。（2026-12-20 完了。ただし計画からの逸脱として、RED → GREEN の 2 回 push はせず、リンクとテストを同時に入れた。失敗は run 50586548498 と run 50589656795 の 2 回で、修正は embed:false 化＋libc++/Metal/Foundation の明示リンク、EXCLUDED_ARCHS への x86_64 追加である。run 50590605405 で全ステップ成功し、PR #28 を main へマージした（merge commit 0fc407e）。main の CI run 50592988673 も全ステップ success。）

## 段階 3: エンジンのアダプタとランタイム

段階 3a は XCFramework に依存しないので、段階 2 と並行して進めてよい。段階 3b は段階 2 のマージ後に行う。

### 段階 3a: テキスト層とランタイム（偽のエンジン）

- 目的: トークン単位の API の上に、日誌の要約が使えるテキスト入出力を作る。`JournalAssistant` をそのまま使えるよう、AgentRunKit の `LLMClient` に適合させる。
- 先に確定すること: 採用版 AgentRunKit（6.1.0-pocket.1）の `LLMClient` の要求メソッドと、既存の `FoundationModelsTextClient` の適合の仕方。採用版 swift-transformers 1.3.5 の Tokenizers で、ローカルのフォルダからトークナイザを読む API と、チャットテンプレートを適用する API（テンプレート変数を渡せるか）。どちらもソースで確かめ、推測で書かない（CLAUDE.md）。上流アプリのサンプリング既定値と停止条件も読んで、設計書に追記する。
- 変更ファイル（追加）: `App/PocketAgent/BigMode/BigModeEngine.swift`（`BigModeEngine` プロトコル。prefill・1 トークン生成・キャッシュ量の設定・解放を、DmengKit の形に合わせて抽象化する）、`App/PocketAgent/BigMode/BigModeTextClient.swift`（`LLMClient` 適合。チャットテンプレートでプロンプトを作り、トークナイズ、prefill、1 トークンずつ生成してテキストの差分を流す）、`App/PocketAgent/BigMode/BigModeRuntime.swift`（`@MainActor @Observable`。ロード済みエンジンを高々 1 つ持ち、状態は `idle` / `loading` / `loaded` / `unloadedForMemory` / `failed`。ロード前に `MLXRuntime.unload()` を呼ぶ。メモリ警告は 1 回目でキャッシュを縮め、2 回目でアンロード）。
- 先に書く失敗テスト（偽のエンジンと偽のプロンプト構築で書く）:
  - `BigModeTextClientTests`: ツールが渡されたらエラーで、エンジンを呼ばない。生成したトークンがテキストの差分として順に流れる。終了トークンで止まる。`maxTokens` で止まる。ストリームを取り消すと生成ループが止まり、エンジンの 1 トークン生成がそれ以上呼ばれない。thinking のタグ（`<think>…</think>`）が出力に残らない。プロンプトと出力の本文がログ・ファイルに書かれない（`MeasurementLog` に本文が増えないこと）。
  - `BigModeRuntimeTests`: ロード中に同じモデルを再要求すると待つ。ロード前に MLX のランタイムが `idle` になる。ロード失敗で `failed`、MLX のランタイムの状態はそれ以上変えない。メモリ警告 1 回目でエンジンのキャッシュ設定が呼ばれ、状態は `loaded` のまま。2 回目で `unloadedForMemory` になりエンジンが解放される。シミュレータでは `simulatorUnsupported`。
- CI での確認: RED はアプリ単体テストだけの失敗。GREEN は全ステップ成功。
- [x] Task 3a-1: `LLMClient` と Tokenizers の API、上流のサンプリング既定値を確かめて設計書に追記する。（2026-12-06 完了。Tokenizers の API は一次情報で確認済み。上流のサンプリング既定値・停止条件は未確認のまま設計書に記録し、段階 2 で確定する。）
- [x] Task 3a-2（RED）: 上の 2 つのテストファイルを push して失敗を確かめる。（2026-12-06 完了。PR #25 の CI run 47634686718（#299）でアプリ単体テスト「Unit tests (iOS Simulator)」だけが failure、他は全て success。）
- [x] Task 3a-3（GREEN）: 3 つの型を実装し、全ステップ成功を確かめてマージする。（2026-12-06 完了。CI run 47645714287 で全ステップ成功（build-and-test、success）。）

### 段階 3b: dmeng の具象エンジン（段階 2 の後）

- 目的: `BigModeEngine` を DmengKit の上に実装する。
- 変更ファイル（追加）: `App/PocketAgent/BigMode/DmengBigModeEngine.swift`（全体を `#if canImport(dmeng)` で囲む。実機では Metal を使い、シミュレータでは `simulatorUnsupported` を返す）、`App/PocketAgentTests/DmengBigModeEngineTests.swift`。
- 先に書く失敗テスト: モデルディレクトリが無いときに「未ダウンロード」のエラー。壊れたファイル（中身の無いファイル）で「ロード失敗」のエラー。既定のディレクトリが `BigModelStore` の保存先と一致する。実モデルがある場合だけ、短い日本語の要約が空でなく返る統合テスト（CI では素通り。`LlamaCppPlamoEngineTests` の前例どおり）。
- CI での確認: RED はアプリ単体テストだけの失敗。GREEN は全ステップ成功。
- [x] Task 3b-1（RED）: テストを push して失敗を確かめる。（2026-12-07 完了。PR #26（作業枝 feat/moe-big-mode-stage3b）。CI run 47660751793 で「Unit tests (iOS Simulator)」だけが failure、他は全て success。）
- [ ] Task 3b-2（GREEN）: 実装し、全ステップ成功を確かめてマージする。（2026-12-07 時点で着手不可。段階 2 の dmeng XCFramework（`Vendor/dmeng.xcframework` と `import dmeng`）が無いと実装できない。段階 2 には着手しない指示のため、このまま待つ。）

## 段階 4: 日誌の要約への接続と排他

- 目的: `bigLocal` を選んだときだけ日誌の要約が大物モードで動くようにし、録音・文字起こしとの排他を入れる。使えないときは理由を出し、小モデルへ黙って替えない。
- 変更ファイル:
  - Core: `ModelSelection.swift`（`ModelChoice.bigLocal`、表示名「大物モード（端末内）」、`ModelUnavailableReason.transcriptionInProgress` と文言。`ModelBackendResolver` は `bigLocal` で Claude の鍵を読まない）、`JournalModelRule.swift`（`JournalBackend.bigLocal`。要約は `bigLocal`、会議の要点は `mlxLocal` に解決する入口を分ける）。
  - App: `App/PocketAgent/Speech/TranscriptionActivity.swift`（追加）、`SpeechCapture`（状態の変化で登録・解除）、`TranscriptionAutoChecker`（`SpeechCapture` を通らずに認識しているなら同じ登録）、`BigModeRuntime`（ロード前の判定と、文字起こし開始で生成を止めてアンロード）、`JournalModelAccess`（`bigLocal` の分岐）、`ChatView` と `MeetingView`（`bigLocal` 選択時の行き先の表示）、`PocketAgentApp`（`TranscriptionActivity` と `BigModeRuntime` を作って渡す）。
- 先に書く失敗テスト:
  - Core（`packages_only` で RED を確かめる）: `ModelChoice` の rawValue の往復と表示名、`bigLocal.isLocal`。`JournalModelRule` が要約を `bigLocal`、会議の要点を `mlxLocal` に解決する。`ModelBackendResolver` が `bigLocal` で鍵を読まない。`transcriptionInProgress` の文言。
  - App: `BigModeJournalTests` — `bigLocal` で未 DL・照合中・ロード失敗・メモリで解放済みのとき、要約が始まらず理由が出て、MLX のクライアントが使われない。文字起こしが動いている間はロードせず `transcriptionInProgress`。大物モードの生成中に文字起こしが始まると生成が止まりアンロードされ、途中まで書けた要約が残る。`bigLocal` でも会議の要点は MLX で作られる。`TranscriptionActivityTests` — `SpeechCapture` の状態が `preparing` / `recording` / `finishing` の間だけ `isActive`、複数の取り込みが重なっても最後の 1 つが終わるまで `isActive`。`NetworkIsolationTests` に、`bigLocal` の日誌の要約（偽のエンジン）で `URLSession.shared` への要求が 0 件であることを足す。
- CI での確認: Core の RED は `packages_only` の実行で Core package tests だけの失敗。App の RED はアプリ単体テストだけの失敗。GREEN は全ステップ成功。
- [ ] Task 4-1（RED）: Core のテストを push し、`packages_only` で失敗を確かめる。
- [ ] Task 4-2（GREEN）: Core を実装する。
- [ ] Task 4-3（RED）: App のテストを push して失敗を確かめる。
- [ ] Task 4-4（GREEN）: App を実装し、全ステップ成功を確かめてマージする。

## 段階 5: 設定画面

- 目的: 設定の「ローカル（端末内）」節に大物モードの行を足し、選択・DL・進捗・キャンセル・削除・容量の説明を出す。
- 変更ファイル: `SettingsView`（小見出し「大物モード（日誌の要約用）」と 1 行、フッターの文言）、`LocalModelRows.swift`（大物モード用の行と確認ダイアログ。`ModelDownloadFlow` を流用できるか、別の小さな流れにするかは実コードを読んで決める）、`JournalModelAccess` の状態表示（`bigLocal` の理由と設定への導線）、`PocketAgentApp`（`BigModelStore` を作って渡す）。
- 先に書く失敗テスト: 未 DL の間は大物モードを選べない。DL 済みなら選べて `ModelSettings.choice` が `bigLocal` で保存される。確認ダイアログの文言に、約 20.4 GB、必要な空き約 30.5 GB、Wi-Fi の推奨、前面にある間だけ進むこと、日誌の要約だけに使うこと、録音・文字起こし中は使えないこと、ライセンス名が入る（文言は 1 か所の定数に置き、テストはそれを見る）。DL 後に削除すると、選択は `bigLocal` のまま、日誌の状態表示が `.modelNotDownloaded` と設定への導線を出す。
- CI での確認: RED はアプリ単体テストだけの失敗。GREEN は全ステップ成功。
- [ ] Task 5-1（RED）: テストを push して失敗を確かめる。
- [ ] Task 5-2（GREEN）: 画面を実装し、全ステップ成功を確かめてマージする。

## 段階 6: entitlement、記録、実機確認（1 回分）

- 目的: increased-memory-limit entitlement を足して TestFlight に載せ、実機の確認を 1 回だけ頼む。
- **所有者作業（Task 6-2 の前に必要）**: App ID で increased-memory-limit の capability を有効にする必要があるか、Codemagic の自動署名がプロビジョニングプロファイルに含めるかを Apple Developer の画面で確かめ、必要なら有効にしてもらう。プロファイルに無い entitlement を足すと TestFlight のビルド全体が署名で落ち、文字起こしの配信まで止まるため、この確認より前に entitlement を main に入れない。
- 変更ファイル: `project.yml`（設計書 4 章の `entitlements` と SDK 条件つきの `CODE_SIGN_ENTITLEMENTS`）、`App/PocketAgent.entitlements`（XcodeGen が生成する）、`docs/verification/<書いた日>-moe-big-mode.md`（実機確認の手順）、`docs/phase0-checklist.md`（「実機で未検証」に 1 項目）、`docs/decisions.md`（ADR-055 の検証欄と状態）。
- テスト: 新しい単体テストは無い。CI では、entitlement を足しても未署名の両ビルドとアプリ単体テスト（ad-hoc 署名のシミュレータ）が通ることを確かめる。entitlement が device 向けの署名にだけ入ることは CI では見えないので、Codemagic の署名つきビルドのログで確かめ、TestFlight に上がることを確かめる（所有者が Codemagic の画面から起動する）。
- 実機確認の束（1 回分、所有者の作業。既存の実機確認の束に載せる）:
  - Wi-Fi で大物モードを DL し、照合を経て「ダウンロード済み」になる。
  - 大物モードを選び、日誌を 1 件要約する。要約が出て、アプリが落ちない。
  - 録音を始めると大物モードが止まり、録音・文字起こしは普段どおり動く。
  - 記入は求めず、上の 3 つが「できた／できなかった」だけを返してもらう。所要時間や速度は測らない。
- [ ] Task 6-1（所有者）: App ID とプロファイルの確認。
- [ ] Task 6-2: entitlement を作業枝で足し、PR の CI 全ステップ成功を確かめてマージする。
- [ ] Task 6-3: 実機確認の手順とチェックリストの項目を書き、ADR-055 の検証欄に CI の run 番号をまとめる。
- [ ] Task 6-4（所有者）: TestFlight のビルドで実機確認の束を 1 回行い、結果をチェックリストに記録する。結果を受けて ADR-055 の状態を更新する。
