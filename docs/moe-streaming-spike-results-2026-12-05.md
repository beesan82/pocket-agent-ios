# ストリーミング MoE スパイク S1〜S3 結果（ADR-054）

- 日付: 2026-12-05
- 対象: ポケット執事（iOS、beesan82/pocket-agent-ios）、ブランチ `feat/moe-streaming-spike`（PR #21、本線へはマージしない）
- 根拠: ADR-054、検討書 `docs/moe-streaming-study-2026-12-05.md` 8 章のスパイク定義
- 実機作業は行っていない。Mac での実行もこの VM では不可のため、S3 はコード読みまで。

## S1 組み込み可否（CI）

### SwiftletCore の Swift Package 追加

- やったこと: `project.yml` の packages に `Swiftlet`（https://github.com/leonickson1/Swiftlet.git、exactVersion 0.1.0）を追加し、アプリターゲットの依存に `SwiftletCore` プロダクトを加えた。`App/Package.resolved` には Swiftlet 本体と、そのマニフェスト経由で新たに必要になるピン（swift-nio 2.101.3、swift-atomics 1.3.1、swift-system 1.7.5）を追加した（計 17 ピン）。SwiftletCore 自体は swift-transformers の Tokenizers のみに依存するが、SwiftPM の解決はマニフェスト全体を対象にするため、サーバ用ターゲットしか使わない swift-nio も解決グラフに入る。ピンの版は Swiftlet v0.1.0 自身の Package.resolved が選んだ版に合わせた（既存のアプリ側ピンと競合するものはアプリ側を維持）。
- 結果: **成功（組み込み可否は「可」）。** CI の全ステップが成功した。特に、パッケージ解決と版ずれ検査（committed pins との照合）を通過し、シミュレータ向け・実機向けの両ビルドで SwiftletCore のコンパイルとリンクが成立し、アプリ単体テストも全て通った。現行依存（mlx-swift-lm 3.32.3、mlx-swift 0.32.3、swift-huggingface 0.13.0、swift-transformers 1.3.5、AgentRunKit フォーク 6.1.0-pocket.1）との衝突は無かった。なお SwiftletCore はリンクされているだけで、アプリのコードからはまだ呼んでいない（実行時の挙動は未確認）。
- 根拠: CI run 47471537654（PR #21、head 72c1fe4）。ステップ内訳: パッケージ解決 03:14-03:15 UTC、シミュレータビルド 03:15-03:21、実機ビルド 03:21-03:25、シミュレータ単体テスト 03:25-03:51、全て success。

### dmeng の XCFramework 化の評価（コード読み・資料ベース。実施はしていない）

- 結論: llama.cpp の前例（`ci/build-llama-xcframework.sh`、ADR-051）と同型で可能と判断する。ただし前提が1つ変わる。上流は iOS アプリ向けに Swift Package の形（リポジトリ直下の `Package.swift`、プロダクト `DmengKit`）も提供しているが、この Package.swift はターゲット設定に `unsafeFlags`（`-mcpu=apple-a16` 等）を含む。SwiftPM は unsafeFlags を含むパッケージを他パッケージの依存として使うことを許さないため、リモート依存としての追加はできない。したがって組み込み経路は、(a) CMake ビルドから XCFramework を作る（llama 前例と同型）、または (b) ソースをベンダーして自前パッケージに含める、のどちらかになる。
- 根拠（prefetchable-store リポジトリ、2026-12-05 クローンして実読）:
  - C API は `bindings/c/public/dmeng_c.h`（359 行）に公開されており、XCFramework のモジュール境界はこのヘッダで切れる。Swift 側の薄いラッパ `DmengKit`（`apps/ios/DmengKit/Dmeng.swift`、308 行）が同梱されている。
  - CMake ビルド（`CMakeLists.txt`）が Mac ツール向けの正規経路で、iOS 向けには上流アプリが Package.swift 経由のソースビルドを使っている。XCFramework 化する場合は、device / simulator 両スライスのビルドと、Metal を含む構成（`src/core/gpu_gemm.mm`、DM_METAL）を CMake 側で再現する必要がある。llama のスクリプトは上流の `build-xcframework.sh` を呼ぶ形だったのに対し、dmeng には相当する上流スクリプトが無いため、スクリプトは新規に書くことになる（工数は llama 前例より大きい）。
  - ライセンスは MIT（リポジトリ直下 LICENSE。モデル重みは上流ライセンスに従う旨の注記あり）。
  - 必要になった場合のワークフロー変更: `ios-ci.yml` に llama と同型のキャッシュ＋ビルドステップ追加が要る。この変更は Muse GitHub App に Workflows 権限が無く API 経由では行えないため（ADR-051 で確認済み）、所有者による GitHub Web UI での適用が必要になる。本スパイクでは変更内容の確定までは行っていない（未実施。D の実装着手が決まった段階で、ステップ差分を用意して所有者に渡す）。

## S2 DL 基盤の拡張（単体テスト）

### やったこと

- テストを先に書いた（TDD。RED の確認は本ブランチ上で実施）:
  - `App/PocketAgentTests/ManifestModelVerifierTests.swift`: マニフェスト解析（正常系、20GB 級サイズ、不正 JSON・空リスト・不正ハッシュの拒否）、照合（一時ディレクトリのフィクスチャで、欠落・サイズ不一致・同サイズ内容違い・サブディレクトリ・複数問題・1MiB を超えるファイルのストリーム読みハッシュ）、glob 選択（`globs + streamingGlobs` で .qpack / store/*.bin / packed_experts/*.bin が選ばれ .md / .zip が選ばれないこと、既存 `selectFiles(_:)` の挙動不変）。
  - `Packages/PocketAgentCore/Tests/PocketAgentCoreTests/DiskSpaceRuleScaleTests.swift`: `DiskSpaceRule` の 20GB 級スケール（phone-small 20,352,447,020 バイト → 必要量 30,528,670,530、境界、オーバーフローなし）。
  - 実際の 20GB ダウンロードはしていない。ネットワークにも触れていない。
- 実装:
  - `App/PocketAgent/MLX/ManifestModelVerifier.swift`（新規）: `{"files": [{path, size, sha256}]}` 形式のマニフェスト解析と、全ファイルのサイズ＋ SHA-256 照合。ハッシュは FileHandle で 1MiB ずつ読み、全体をメモリに載せない。パストラバーサルを含むエントリはファイルを開かず `.missing` として扱う。エラーは専用型 `ManifestError`（本文やパスを載せない）。
  - `HubModelDownloader` に `streamingGlobs`（`["*.qpack", "*.bin"]`）と `selectFiles(_:globs:)` を追加し、既存の `selectFiles(_:)` はそれへ委譲する形に変えた（既存の呼び出しと挙動は不変）。

### 結果

- **DiskSpaceRule のスケール確認: 成功。** Core パッケージテストは全 CI ランで成功しており、`DiskSpaceRuleScaleTests` は既存実装（`modelBytes + modelBytes / 2` の整数演算）のまま通った。実装の変更は不要だった。
- **マニフェスト照合と glob 拡張: 未確定（CI のアプリ単体テストが失敗）。** 詳細は次のとおり。
  - RED ラン（run 47479952799、テストのみのコミット ccb66b8）: Core / Runtime パッケージテスト成功、両ビルド成功、アプリ単体テストのみ失敗。未実装のためテストターゲットが通らない、という想定どおりの RED。
  - 実装投入後のラン（run 47481574718、ff37c0b）と、コメントのみの変更での再実行（run 47485256451、f6ca7e7）: いずれもパッケージテスト・両ビルドは成功し、アプリ単体テストのステップだけが失敗した。再実行でも同じ結果のため、フレークではなく決定的な失敗と判断する。
  - **失敗したテストの特定はできていない。** この環境から読める CI の情報は公開 API のステップ成否とアノテーションまでで、アノテーションは汎用の「exit code 65」しか返さない。CI がアップロードする test.log（アーティファクト）の取得手段がコネクタに無い。コードの実読では、テストと実装の食い違い（API 形・期待値・glob の fnmatch 意味論）は見つからなかった。
  - 切り分け（新規テストファイルを外しての再実行）は、リモートへのファイル削除を伴う push の承認が時間切れになったことと、1サイクル約50分のコストから、本スパイクでは完了できなかった。残作業として明記する: (1) test.log を読める環境（所有者の gh 認証など）で失敗テストを特定する、(2) 特定できない場合は新規テストの二分探索で範囲を絞る。
  - 追記（2026-12-05 15:45、スパイク後の見直し）: run 47485256451 にはアーティファクト `ci-evidence`（id 15919065580、約360KB、未失効）が存在する。匿名でのダウンロードは 401 で、Muse GitHub コネクタの MCP カタログ（46ツール）にもアーティファクト取得の手段は無いため、この環境からは依然として読めない。所有者が GitHub の画面から `ci-evidence` を落として渡せば、その場で失敗テストを特定できる。
  - 同じ見直しでの静的再読の結果、新規テストと実装に確定的な食い違いは見つからなかった。ただし第一の疑いとして残るのは `ManifestModelVerifier.sha256Hex` の EOF 扱い（`FileHandle.read(upToCount:)` が EOF で nil を返すか空 Data を返すか）。もし nil なら、正常系の照合テストが軒並み失敗する。実行で確かめるまでは仮説として扱うこと。
- 根拠: CI run 47479952799（RED）、47481574718 / 47485256451（実装後、いずれも単体テストステップのみ failure、他は全て success）。
- **修正と GREEN（2026-12-05 夜）:** 失敗していたテストは `ManifestModelVerifierTests` の5件（`verifyReturnsNoProblemsForCompleteSet` / `verifyReportsMissingFile` / `verifyChecksFilesInSubdirectories` / `verifyReportsOneProblemPerOffendingFile` / `verifyHashesFilesLargerThanOneReadChunk`）。根本原因は `App/PocketAgent/MLX/ManifestModelVerifier.swift` の `sha256Hex(of:)`（93〜108行目付近）で、`FileHandle.read(upToCount:)` が EOF で空の Data ではなく nil を返すため、どのファイルでも最終読み取りで guard が失敗し、計算済みのハッシュが破棄されて全件 `hashMismatch` になっていた（空ファイルでは最初の読み取りが既に EOF）。修正は読み取りを EOF で空の Data を返す `readData(ofLength:)` のループへ置換し、チャンク（1MiB）は `autoreleasepool` で囲んだ。他の関数とテストファイルは不変。修正コミット `649dda2` の CI run 47505955289（build-and-test、2026-12-05 19:15 JST 完了）が conclusion `success` で GREEN。修正は Claude Code（モデル `claude-fable-5-2`）に委ね、diff は `sha256Hex(of:)` のみであることを確認済み。

## S3 経路の確認（コード読み）

対象: Swiftlet v0.1.0（タグ commit 36085b4445528d901dd1a8549637d96f65d6ae2f）と prefetchable-store（dmeng、2026-12-05 の main）をクローンして実読した。Mac 実行はしていない（未確認事項に明記）。

### Swiftlet（A）

- `SwiftletSession` の公開 API は `streamChat(messages:maxNew:options:cancellation:)` のみで、入力は role/content の辞書配列、出力はテキストの AsyncThrowingStream である（`Sources/SwiftletCore/SwiftletSession.swift`、723 行）。
- **LanguageModel 適合: そのままでは載らない。** `SwiftletSession` は Foundation Models の `LanguageModel` に適合していない。現行経路の `MLXLanguageModel`（mlx-swift-lm 3.32.3、Libraries/MLXFoundationModels）が実装しているプロトコル面は、`LanguageModel` 本体に加えて `LanguageModelExecutor` の `respond`（Transcript を受け、ツールコールや誘導生成のイベントを返す）までを含む大きなもので、適合させるには Transcript 変換とイベント返却を持つアダプタを新規に書く必要がある。テキスト入出力だけのアダプタなら不可能ではないが、スパイクの範囲では「適合させる口はプロトコル側に存在するが、Swiftlet 側に用意は無い」が確定事項である。
- **ツール呼び出しの口: 無い。** SwiftletCore 全体を検索しても、ツール定義を受け取る引数、ツールコールの解析・返却は存在しない（"tool" の出現は、特殊なツールタグをサンプリングから禁止するコメントのみ。`SwiftletSession.swift` L119 付近）。基盤側には `TextGenerator.tokenStream(promptIds:)` というトークン単位の公開 API はあるため、ツールコールを自前プロトコルで実装する余地自体はあるが、それは新規開発である。
- **会話キャッシュの書き込み先: メモリ内のみ。** 会話の継続状態は `SwiftletSession` のプロパティ（`convState: QwenCPUModel.DecodeState`、`lastMessages`、`lastReplyText`）に保持され、ディスクには書かれない（同ファイル L183-186 付近）。SwiftletCore のディスク書き込みは、モデルファイルの配置（`Qpack.swift` の repack、`StreamingInstaller.swift` のダウンロード進捗ファイル・manifest・config のモデルディレクトリ内への書き込み）に限られ、会話内容を含む書き込みは無い。したがって 6.6 の懸念（会話キャッシュが機微データとしてディスクに残る）は、Swiftlet については「残らない」が答えになる。

### dmeng（B）

- **エンジンと DL の分離: 可能（設計上そうなっている）。** `DmengModel(modelDir:options:)` はローカルディレクトリのパスを受けて開く（`apps/ios/DmengKit/Dmeng.swift` L88-）。ダウンロードはアプリ側の責務で、上流アプリ（MovedStore）は HF からの DL（全ファイル SHA-256 照合、レジューム、バックグラウンド）をアプリ層で実装している。現行の「ユーザー起点 DL のみ」の規律に合わせて当方のストアで落とし、エンジンにはローカルパスだけを渡す形が取れる。検討書 6.2 の未確認事項はこれで解消する。
- **API の形: トークン単位。** DmengKit の公開面は `prefill` / `step` / `stepSample` / `sync`（トークン ID 列と logits）で、チャットテンプレート、トークナイザ、会話管理は含まない（上流アプリは swift-transformers で別途実装）。LanguageModel 適合もツール呼び出しも、アプリ側で作ることになる（Swiftlet よりさらに下の層）。
- **エンジンが書くファイル:** モデルディレクトリ内に派生ルーター（`.dmeng/`）を生成し、manifest の sha256 と照合する（HF README）。会話の保存は上流アプリ側の機能（保存済みチャット状態、最大 0.6GB）で、エンジン自体は会話内容を書かない。当方では会話は SwiftData（StoreFileGuard の対象）に置く現行設計のままにできる。
- **entitlement の要否（検討書 9 章の未確認への部分回答）:** 上流アプリは `com.apple.developer.kernel.increased-memory-limit` を使っている（`apps/ios/README.md`、`MovedStore/MovedStore.entitlements`、device ビルドのみ）。phone-small の iPhone 15 Plus 実測（2.9GB）はこの entitlement ありのアプリでの値と読むのが正しい。iPhone 15（無印）で同 entitlement が使えるか・上限がいくつかは引き続き未確認。

### S3 の未確認事項

- Mac での実動確認（prefill 速度、出力の質）は行っていない。この VM では Mac 実行ができない。
- `LanguageModel` プロトコルの要求仕様そのものは Apple のフレームワーク側のもので、ここでの記述は MLXLanguageModel の実装からの読み取りに基づく。
- dmeng のメモリ警告時のキャッシュ挙動（検討書 6.4）は、C API に `dm_set_cache_bytes` と spare memory の pause がありアプリ側から制御できる形であることは確認したが、実挙動は未確認。

## 全体の未確認事項

- iPhone 15（無印）・iPhone 17e での実測（性能・メモリ・Jetsam）は一切行っていない（実機が要る範囲は本スパイクの対象外。検討書 8 章）。
- SpeechAnalyzer との同時使用時のメモリ競合は未確認のまま。ADR-054 の排他（録音・文字起こし中は大物モードを起動しない）が設計制約として記録されている。
- 18〜21GB 級 DL の App Store 審査上の扱いは未確認のまま。
