# 設計: ストリーミング MoE の大物モード（D × B、ADR-055）

日付: 2026-12-06
関連: ADR-054（検討・スパイクの例外と設計制約）、ADR-055（D の実装開始）、ADR-050 / ADR-051（PLaMo と llama.cpp XCFramework の前例）、ADR-052（Hub の個別ファイル取得）、`docs/moe-streaming-spike-results-2026-12-05.md`（スパイク S1〜S3 の結果）
計画: `docs/superpowers/plans/2026-12-06-moe-big-mode.md`

検討書 `docs/moe-streaming-study-2026-12-05.md` は、この設計を書いた時点のリポジトリ（main 1396724）に存在しない（ADR-054 とスパイク結果の文書からは参照されている）。本書で検討書の章番号を挙げる箇所は、ADR-054・ADR-055・スパイク結果の文書の記述を経由した参照であり、検討書の本文は読めていない。検討書にしか無い数値や判断は本書に入れていない。

## 背景

所有者は 2026-12-06 に D（段階導入）の実装開始を決めた（ADR-055）。構成は D × B で、既定モデルは現行の Qwen2.5-1.5B（`MLXModelRegistry.default`）のまま、Qwen3.6-35B-A3B を任意ダウンロードの「大物モード」として足す。エンジンは dmeng（prefetchable-store）を使う。

スパイクで分かっていることは次のとおり。

- dmeng の上流 `Package.swift` は `unsafeFlags`（`-mcpu=apple-a16` 等）を含むため、リモートの Swift Package 依存にはできない（S1）。
- C API は `bindings/c/public/dmeng_c.h`（359 行）で切れる。Swift の薄いラッパ `DmengKit`（`apps/ios/DmengKit/Dmeng.swift`、308 行）が同梱されている。ライセンスは MIT（S1）。
- エンジンはローカルのモデルディレクトリを受けて開く（`DmengModel(modelDir:options:)`）。DL はアプリ側の責務である（S3）。
- 公開 API はトークン単位（`prefill` / `step` / `stepSample` / `sync`）で、チャットテンプレート・トークナイザ・会話管理は含まない（S3）。
- エンジンはモデルディレクトリ内に派生ルーター（`.dmeng/`）を作り、manifest の sha256 と照合する。会話内容は書かない（S3）。
- 上流アプリは `com.apple.developer.kernel.increased-memory-limit` を device ビルドだけで使っている。phone-small の iPhone 15 Plus 実測 2.9GB はこの entitlement ありの値である（S3）。
- DL 基盤の部品（`ManifestModelVerifier`、`HubModelDownloader.streamingGlobs` / `selectFiles(_:globs:)`、`DiskSpaceRule` の 20GB 級スケール）は main に入っており、CI はグリーン（S2、run 47505955289）。

## 範囲

やること:

- 大物モードのモデル定義・DL・検証・削除。
- dmeng の XCFramework 化と CI・Codemagic への組み込み。
- dmeng の上にテキスト入出力を作るアダプタ（AgentRunKit の `LLMClient` 適合、ツールなし）。
- 日誌の要約（`JournalAssistant.summarize`。タイトルと本文に整える処理を含む）への接続。
- 録音・文字起こしとの排他、MLX モデルとのメモリの譲り合い。
- 設定画面の選択肢・DL 導線・容量の説明。

やらないこと:

- 既定モデルの変更。
- チャット、エージェント（ツール呼び出し）、日誌への質問（`JournalLookup`）、会議の要点（`updateMeetingNotes`）への大物モードの適用。
- A（Swiftlet）の利用。S1 で組み込み確認のためだけに足した SwiftletCore 依存は外す（計画の段階 0）。
- バックグラウンド DL（後述「レジューム」）。

## 1. dmeng の組み込み方式

### 結論: 経路 (a) CMake ビルドから XCFramework を作る

dmeng のエンジン本体（C / C++ / Objective-C++）は、ピン留めした上流コミットから CMake で iOS device と iOS simulator の 2 スライスをビルドし、`Vendor/dmeng.xcframework` にまとめる。バイナリはリポジトリにコミットせず、CI と Codemagic はキャッシュから復元する。ADR-051 の llama.cpp と同型である。

Swift 側は、同梱の `DmengKit/Dmeng.swift` をピン留めコミットから写して `App/PocketAgent/BigMode/DmengKit/` に置く（MIT の著作権表示を残す）。写すのはこの 1 ファイルだけで、エンジンのソースはリポジトリに入れない。Swift 6 の strict concurrency（`project.yml` の `SWIFT_STRICT_CONCURRENCY: complete`）でそのまま通るかは未確認で、通らない場合は写した側で最小限直し、差分を同じディレクトリの README に書く。

### 判断の材料

| 観点 | (a) XCFramework 化 | (b) ソースのベンダー |
|---|---|---|
| 前例 | ADR-051 の llama と同型。キャッシュ、スタンプ、Codemagic の揃え方がそのまま使える | 前例なし |
| ビルドスクリプト | 上流に build-xcframework 相当が無く、新規に書く（工数は llama より大きい） | 不要 |
| Metal 構成 | `DM_METAL` と `src/core/gpu_gemm.mm` を CMake で再現する必要がある | 上流アプリの Package.swift 経由のソースビルドに乗れる |
| CI の所要時間 | 初回だけビルドし、以後はキャッシュ復元 | 毎回 Xcode がエンジンのソースをコンパイルする |
| リポジトリ | 上流のソースを持たない。追随はピンの書き換えとキャッシュ無効化だけ | 上流のソースを抱え、追随のたびに写し直す |
| ワークフロー変更 | `ios-ci.yml` にステップ追加が要り、所有者の Web UI 作業が 1 回要る | 不要（ただし `unsafeFlags` をローカルパッケージで使えるかは未確認） |
| 両スライス | スクリプトで device / simulator を作り分ける | SwiftPM が作り分ける |

(a) を採る理由は 3 つある。CI の所要時間が毎回は増えないこと、上流のソースをリポジトリに抱えずピン 1 行で追随できること、llama で動いている運用（キャッシュキー、スタンプ、Codemagic）をそのまま使えることである。代わりに、スクリプトの新規作成と所有者の Web UI 作業 1 回を引き受ける。

(b) は退路として残す。段階 2 で Metal 構成を CMake で再現できない（device スライスの Metal ビルドが通らない）と分かった場合に限り、(b) へ切り替え、その時点で ADR に追記する。

### XCFramework の形

- 静的ライブラリの XCFramework とする（`xcodebuild -create-xcframework -library <lib> -headers <headers>` を 2 スライス分）。headers には `dmeng_c.h` と `module.modulemap`（モジュール名 `dmeng`）を置き、Swift から `import dmeng` で C API を呼べるようにする。
- 上流の CMake が出す成果物が静的ライブラリ 1 本か複数か、Metal のシェーダを別ファイル（metallib など）で持つかは未確認。複数なら `libtool -static` で 1 本にまとめ、シェーダが別ファイルならアプリのリソースとして同梱する。どちらも段階 2 で上流の `CMakeLists.txt` を読んで決め、本書に追記する。
- エンジンは C++ と Objective-C++ を含むため、アプリのリンクに C++ 標準ライブラリと Metal・Foundation が要る見込みである。`project.yml` で足す設定（`OTHER_LDFLAGS` など）は段階 2 で CI のリンク結果を見て確定する。
- simulator スライスはコンパイルとリンクのためだけにある。シミュレータでは大物モードを動かさない（MLX と同じく `simulatorUnsupported` を返す）。simulator 向けで Metal 構成のビルドが通らない場合は、simulator スライスだけ `DM_METAL` を切ってよい。

### ビルドスクリプト `ci/build-dmeng-xcframework.sh`（新規）

役割は `ci/build-llama-xcframework.sh` と同じで、ピン留めした上流から XCFramework を作り `Vendor/dmeng.xcframework` に置く。

- 冪等にする。`Vendor/dmeng.xcframework` とスタンプ `Vendor/.dmeng-xcframework-version` があり、スタンプがピンと一致すれば何もせず終わる。
- cmake が無ければ `brew install cmake`（llama と同じ）。
- 作業ディレクトリは `.dmeng-build`（終わったら消す）。
- 上流を浅く取得し、ピンのコミットに固定する。
- device（`iphoneos`、arm64、`DM_METAL` 有効）と simulator（`iphonesimulator`、arm64）を別々に CMake で構成・ビルドし、静的ライブラリとヘッダを集めて XCFramework を作る。
- ビルド後、上流ソースに通信の API（URLSession、ソケット、curl など）の呼び出しが無いことを grep で確かめ、見つかったら失敗させる。エンジンが通信しないことを前提にした金庫の扱い（後述 8 章）を、追随のたびに機械的に確かめるためである。

### 上流の追随方針

- ピンはスクリプト冒頭の 1 か所に置く（`DMENG_REPO` と `DMENG_COMMIT`）。上流にタグがあればタグの指すコミット SHA を、無ければスパイクで読んだ時点に近いコミットの SHA を使う。上流リポジトリの URL とスパイクで読んだコミットの SHA は、スパイク結果の文書に記録が無く未確認であり、段階 2 の最初に確定して本書と ADR-055 に追記する。
- llama は `--branch b12224` でタグを取ったが、コミット SHA は `--branch` に渡せないため、`git init` → `git fetch --depth 1 origin <SHA>` → `git checkout FETCH_HEAD` の形にする。
- ピンを上げるときはスクリプトの 1 行だけを変える。キャッシュキーはスクリプトのハッシュなので、ピンの変更で自動的に作り直しになり、ワークフローの変更は要らない（llama のキーは版の文字列もキーに含めているが、dmeng では所有者作業を増やさないために含めない）。
- 追随は必要が生じたとき（不具合修正、iOS の更新で壊れたとき）だけ行い、定期的には上げない。上げたら ADR に版と理由を書く。

### CI への組み込み

`ios-ci.yml` に、llama と同型の「キャッシュ復元」と「ビルド」の 2 ステップを llama の直後に足す。

- キャッシュの対象は `Vendor/dmeng.xcframework` と `Vendor/.dmeng-xcframework-version`。
- キャッシュキーは `dmeng-xcframework-v1-${{ hashFiles('ci/build-dmeng-xcframework.sh') }}`。ピンはスクリプトの中にあるので、スクリプトのハッシュだけでピンの変更もスクリプトの変更も拾える。`v1` は、スクリプトを変えずにキャッシュを捨てたいときに上げる。
- ビルドステップは `if: ${{ !inputs.packages_only }}`（パッケージテストだけの実行では作らない）。
- 初回ビルドの所要時間は未確認。llama の初回ビルドに dmeng の初回ビルドが重なる実行（両方のキャッシュが無いとき）を考え、ジョブの `timeout-minutes` を 60 から 90 に上げる（Codemagic の `max_build_duration` と同じ値）。所有者の Web UI 作業を 2 回にしないため、同じ変更に含める。

### Codemagic

`codemagic.yaml` はワークフローファイルではないので、エージェントが通常のコミットで変えられる。`cache_paths` に `Vendor/dmeng.xcframework` と `Vendor/.dmeng-xcframework-version` を足し、llama のビルドの直後に `bash ci/build-dmeng-xcframework.sh` のステップを足す。`max_build_duration: 90` で llama と dmeng の初回ビルドが両方収まるかは未確認で、超えた場合は値を上げる。

### 段階 2 で確定した値（2026-12-07）

2026-12-07 に上流をクローンして読んだ結果である。

- 上流リポジトリは https://github.com/jalenluorion/prefetchable-store である（モデル側 HF リポジトリの README が一次情報）。
- 上流にタグは無い。ピンは `c391baa73a53d4b26df27a213e616c9d029dcf3d` で、2026-12-03 の main HEAD である。スパイク S3 が読んだ 2026-12-05 時点の main もこのコミットで、2026-12-07 時点でも HEAD のまま。上の「上流の追随方針」の「タグが無ければスパイクで読んだ時点に近いコミット」に当たる。
- CMake の成果物は静的ライブラリ 4 本（`msfmt`、`dmengcore`、`dmengserve`、`dmeng_c`）である。C API の境界は `dmeng_c` で、`dmengserve` と `dmengcore` を PUBLIC リンクし、`dmengcore` は `msfmt` を PUBLIC リンクする。スクリプトは `dmeng_c` ターゲットだけをビルドし（実行ファイル群は作らない）、スライスごとに 4 本を `libtool -static` で `libdmeng.a` 1 本にまとめる。
- `DM_METAL` は CMake の option で、APPLE では既定で ON になる。スクリプトは device で `-DDM_METAL=ON` を明示し、simulator は上流の既定のままにする。
- Metal シェーダは `src/core/gpu_gemm.mm` に文字列で埋め込まれ、実行時にコンパイルされる。別ファイルの metallib は無いので、アプリのリソースとして同梱するものは無い。
- 公開ヘッダは `bindings/c/public/dmeng_c.h`（359 行。`bindings/c/dmeng_c.h` と同一）。XCFramework の headers にはこれと `module.modulemap`（モジュール名 `dmeng`）を置く。
- ピン時点で `src/`・`bindings/`・`include/` に URLSession、ソケット、curl などの通信 API の呼び出しは無い。スクリプトは取得後・ビルド前に同じ範囲を grep し、見つかったら失敗させる（上の「ビルドスクリプト」では「ビルド後」と書いたが、ビルドの前に確かめる形にした）。

注意点: `DM_ARCH` は CACHE 変数で、既定は `-mcpu=apple-m4` である。これが iPhone 15 の A16 で安全か（M4 世代の命令が A16 で動かない恐れが無いか）は未確認である。スクリプトでは既定のまま触らず、Task 2-4 の CI ビルドと段階 6 の実機確認で確かめる。

## 2. オーナーが GitHub Web UI で適用する変更

`.github/workflows/ios-ci.yml` の変更は、Muse GitHub App に Workflows 権限が無く API 経由では行えない（ADR-051、403 Resource not accessible by integration）。この節の変更だけは所有者が GitHub の Web UI で適用する。それ以外の変更（スクリプト、`project.yml`、`codemagic.yaml`、Swift コード）はエージェントが行う。

### 適用する差分

`jobs.build-and-test` の `timeout-minutes` と、llama のビルドステップの直後の 2 ステップである。

```diff
   build-and-test:
     runs-on: xcode-27
-    timeout-minutes: 60
+    timeout-minutes: 90
     steps:
@@
       - name: Build llama.xcframework (llama.cpp b12224, ADR-051)
         if: ${{ !inputs.packages_only }}
         run: bash ci/build-llama-xcframework.sh
 
+      - name: Restore dmeng.xcframework cache
+        uses: actions/cache@v4
+        with:
+          path: |
+            Vendor/dmeng.xcframework
+            Vendor/.dmeng-xcframework-version
+          key: dmeng-xcframework-v1-${{ hashFiles('ci/build-dmeng-xcframework.sh') }}
+
+      - name: Build dmeng.xcframework (prefetchable-store, ADR-055)
+        if: ${{ !inputs.packages_only }}
+        run: bash ci/build-dmeng-xcframework.sh
+
       - name: Core package tests
         working-directory: Packages/PocketAgentCore
         run: swift test
```

Web UI に貼るときは、`Build llama.xcframework` ステップの `run:` 行の次の空行のあとに、次の 11 行をそのまま入れる（インデントは `- name:` が空白 6 個）。

```yaml
      - name: Restore dmeng.xcframework cache
        uses: actions/cache@v4
        with:
          path: |
            Vendor/dmeng.xcframework
            Vendor/.dmeng-xcframework-version
          key: dmeng-xcframework-v1-${{ hashFiles('ci/build-dmeng-xcframework.sh') }}

      - name: Build dmeng.xcframework (prefetchable-store, ADR-055)
        if: ${{ !inputs.packages_only }}
        run: bash ci/build-dmeng-xcframework.sh
```

あわせて `timeout-minutes: 60` を `timeout-minutes: 90` に書き換える。

### 適用する枝とタイミング

所有者には、main ではなく段階 2 の作業枝（PR の枝）に Web UI でコミットしてもらう。順序は次のとおりで、main には「スクリプトはあるのにステップが無い」「ステップはあるのにスクリプトが無い」「リンクするのに XCFramework が作られない」のどの状態も入らない。

1. エージェントが作業枝に `ci/build-dmeng-xcframework.sh` と `codemagic.yaml` の変更を push する。この時点ではどこからも呼ばれず、`project.yml` もまだリンクしないので、CI はグリーンのまま。
2. 所有者が同じ作業枝に、上の差分を Web UI でコミットする。PR の CI でスクリプトが初めて走る。失敗しても壊れるのは作業枝だけで、main は無傷である（スクリプトの修正はエージェントが作業枝に push する）。
3. スクリプトがグリーンになったら、エージェントが `project.yml` のリンクと、リンクを確かめる最小のテストを同じ作業枝に push する。
4. PR の CI が全ステップ成功したら main へマージする。スクリプト、ワークフロー、リンクが同時に main へ入る。

所有者が main への直接コミットを選ぶ場合は、手順 1 を先に main へマージしておく必要がある。そのうえでの所有者のコミットは main 上でスクリプトを初めて走らせることになり、スクリプトが失敗すると main が赤くなる（所有者に通知メールが飛ぶ）。そのため作業枝での適用を勧める。

### ワークフロー変更が入るまで CI を壊さない段階設計

大物モードのコードのうち、dmeng の XCFramework に依存するのはエンジンの具象型（`DmengBigModeEngine`）とリンク確認のテストだけにする。それ以外はエンジンを抽象（`BigModeEngine` プロトコル）越しに扱い、テストは偽のエンジンで書く。これで計画の段階 1（ストア）と段階 3 の前半（テキスト層とランタイム）は、所有者の作業を待たずに進めて main に入れられる。

- `project.yml` に `framework: Vendor/dmeng.xcframework` を足すのは、手順 3（ワークフローが作業枝に入った後）に限る。先に足すと、ADR-051 の run 42837072384 と同じく、XCFramework が無くてビルドが落ちる。
- `DmengBigModeEngine` と写した `Dmeng.swift` のファイルは、全体を `#if canImport(dmeng)` で囲む。リンクが無い環境（手元、`packages_only`、何かの理由でキャッシュもビルドも無い実行）でもアプリのコンパイルが通り、大物モードは「このビルドでは使えません」と明示される（後述 5 章）。
- ワークフローに頼らずに済ませる案として、`ci/build-llama-xcframework.sh` の末尾から dmeng のスクリプトを呼ぶ形も考えたが、採らない。llama のキャッシュキーとキャッシュパスに dmeng が含まれないため、毎回 dmeng をビルドし直すことになるからである。

## 3. 20GB 級モデルのダウンロードと保管

### 方針

当方のストアがユーザー起点で DL し、エンジンにはローカルのディレクトリパスだけを渡す（S3 でエンジンと DL の分離を確認済み）。エンジンに DL させる経路は作らない。

### 取得元とファイル構成

- 対象は phone-small のセットで、合計 20,352,447,020 バイト（S2 のテストで使った値）。
- Hugging Face のリポジトリ ID と revision は、スパイク結果の文書に記録が無く未確認である。段階 1 の最初に確定し、`BigModel` の定数として revision をコミット SHA でピン留めする（PLaMo の前例どおり、`main` ではなく SHA にする）。確定した値は本書と ADR-055 に追記する。
- ファイル構成は、S2 のテストで扱った `*.qpack`、`store/*.bin`、`packed_experts/*.bin` に、既存の `HubModelDownloader.globs`（`*.safetensors`、`*.json`、`*.txt`、`*.model`、`*.tiktoken`）が拾う設定・トークナイザ類を足したものを想定する。選択は `HubModelDownloader.selectFiles(_:globs:)` に `globs + streamingGlobs` を渡して行う（`*.md`、`*.zip` は選ばれないことを S2 で確認済み）。
- セットにトークナイザとチャットテンプレート（`tokenizer.json`、`tokenizer_config.json` など）が含まれるかは未確認。含まれない場合の取得元は段階 1 で決める。
- 上流のマニフェストのファイル名と形式は未確認。`ManifestModelVerifier` が読むのは `{"files": [{path, size, sha256}]}` の形で、S2 のテストは当方のフィクスチャで書いている。上流の形式が違えば、上流の形式からこの形へ変換する関数を段階 1 で足し、テストを付ける。
- 上の項目は段階 1 で確定した。ファイル選択は globs ではなくマニフェストの parts で行う（本章末「段階 1 で確定した値」）。

### スパイク部品の再利用

- ファイル選択: `HubModelDownloader.selectFiles(_:globs:)` と `streamingGlobs`。既存の MLX の DL は `globs` だけを使い続け、20GB 級のファイルを取りに行かない（S2 の設計どおり）。
- 照合: `ManifestModelVerifier.parseManifest` と `verify(directory:entries:)`（全ファイルのサイズと SHA-256。1MiB ずつ読み、全体をメモリに載せない）。
- 容量: `DiskSpaceRule`。必要量は本体の 1.5 倍で、phone-small では 30,528,670,530 バイト。表示は既存の `ModelUnavailableReason.insufficientDiskSpace` の書式（GB、小数 1 桁）に揃える。

### 型の置き方

- `BigModel`（モデル定義）、`BigModelStore`（状態）、`HubBigModelDownloader`（取得）を `App/PocketAgent/BigMode/` に置く。`MLXModelInfo` と `MLXModelRegistry.all` には混ぜない（5 章）。
- `HubBigModelDownloader` の取得部分は `HubModelDownloader.download` と同じ形（`HubClient(cache: nil)`、`listFiles` → 選択 → `downloadFile` を 1 ファイルずつ、実サイズを重みにした集約進捗）にする。キャッシュなしのスナップショット API は使わない（ADR-052）。

### `MLXModelStore` の規律の流用

`BigModelStore` は `MLXModelStore` / `PlamoModelStore` と同じ意味論を持つ。

- DL はユーザーの操作でだけ始める。起動時や選択時に自動で始めない。
- モバイル通信（高価なネットワーク）では `needsConfirmation` を返し、確認を取ってから始める。
- 同時に走る DL は 1 つ。`BigModelStore` 自身の DL 中は `busy` を返す。加えて、MLX と PLaMo のストアが DL 中なら大物モードの DL を始めず、大物モードの DL 中は MLX と PLaMo の DL も始めない（20GB 級の DL と他の DL を重ねない）。
- 状態は `notDownloaded` / `downloading(進捗)` / `verifying` / `downloaded` / `failed(文言)`。`verifying` は大物モードだけの状態で、全ファイルの SHA-256 照合中を表す。
- キャンセルと削除の意味論（キャンセル後も書き込み中のタスクが終わるまで `busy`、DL 中の削除は終了後に実行）は `MLXModelStore` と同じにする。
- 保存先は `Application Support/Models/models/<リポジトリ ID>`（`MLXModelStore.baseDirectory` の下、MLX・PLaMo と同じ配置）。
- DL を始めるときに保存先をバックアップ除外にする（既存の DL と同じ `isExcludedFromBackup`）。モデルは取り直せるデータなので、バックアップに載せない。
- シミュレータでは DL しない（既存と同じ）。

### 照合と「ダウンロード済み」の判定

- DL が全部終わったら、全ファイルを `ManifestModelVerifier.verify` で照合する。問題が 1 つでもあれば `failed` にし、エンジンには渡さない。
- 照合に通ったら、モデルディレクトリに照合済みの印（マニフェスト自体の SHA-256 を書いた小さなファイル）を置く。起動時の `refresh()` は 20GB を毎回ハッシュし直さず、印がマニフェストと一致することと、全ファイルのサイズがマニフェストと一致することだけを見る。
- 20GB 全体の SHA-256 照合にかかる時間は未確認。照合中は `verifying` を表示し、キャンセルできるようにする。

### レジューム

`HubClient.downloadFile`（swift-huggingface 0.13.0）が途中から再開できるかは未確認である。設計上は次のように扱う。

- 未確認のまま進める部分: ファイル単位の再開。再試行のとき、マニフェストどおりのサイズが既にあるファイルは取り直さない（`PlamoModel` の `prepareForDownload` と同じ考え方。照合は最後の全体照合で行う）。サイズが違うファイルは消して取り直す。これで、途中で失敗しても失うのは取得中だった 1 ファイル分になる。
- 確認が必要な部分: ファイル内の途中再開。1 ファイルの最大サイズが未確認なので、ファイル単位の再開で十分かは分からない。段階 1 で採用版の swift-huggingface のソースを読み、`downloadFile` が Range 指定や一時ファイルの引き継ぎを持つかを確かめて本書に追記する。持たない場合も初版ではファイル単位の再開に留める。
  - 段階 1 で確定: 当方の構成ではファイル内レジュームは効かず、ファイル単位の再開に留める（本章末「段階 1 で確定した値」）。
- バックグラウンド DL（アプリがバックグラウンドに回っても続く DL）は初版では作らない。既存の DL と同じく、アプリが前面にある間だけ進む。上流アプリはバックグラウンド DL を実装しているが（S3）、当方で足すかは実機の様子を見てから決める。

### エンジンが書く派生ルーター（`.dmeng/`）

- エンジンはモデルディレクトリ内に `.dmeng/` を作る。これは重みから導出されるデータで、機微情報ではない。
- `ManifestModelVerifier` はマニフェストに載ったファイルだけを見るので、`.dmeng/` があっても照合は変わらない。
- 削除はモデルディレクトリごと消すので、`.dmeng/` も一緒に消える。
- バックアップ除外は保存先のディレクトリに付けており、その下の `.dmeng/` も対象になる。
- `.dmeng/` の大きさは未確認。`DiskSpaceRule` の 1.5 倍の余裕に収まるかも未確認である。

### 会話をエンジンに書かせない

日誌の本文と要約は現行どおり SwiftData（`StoreFileGuard` の対象）と下書きストアに置く。アダプタはプロンプトと生成文をファイルにもログにも書かない。上流アプリの「保存済みチャット状態」の機能は使わない。

### 段階 1 で確定した値（2026-12-06）

計画の Task 1-1 で、Hugging Face のリポジトリ API、`moved-store.json`、swift-huggingface 0.13.0 のソースを読んで次を確定した。上の「取得元とファイル構成」と「レジューム」で未確認としていた項目は、ここが最新である。

取得元:

- リポジトリ ID: `jalenluorion/Qwen3.6-35B-A3B-prefetchable-store`
- revision: `acfd3ab70092e5479842714a9c74934f4c0919bd`（コミット SHA でピン留めする）
- 重みのライセンス: Apache-2.0（リポジトリの `LICENSE` が phone-small の parts に含まれ、`moved-store.json` の `source.license` も `apache-2.0`）

マニフェスト:

- リポジトリ直下の `moved-store.json`。`format` は `"moved-store"`、`format_version` は `"1.0"`。
- マニフェスト自身は parts に含まれず、最初に取得する（マニフェスト内の `bytes_rule` にもそう書かれている）。
- セットはマニフェストの `profiles` で切り分ける。`phone-small` プロファイルの `parts` は 49 件で、各 part は `path` / `bytes` / `sha256` を持つ。49 件の合計は 20,352,447,020 バイトで、本書の想定値と一致した。
- `ManifestModelVerifier` が読む `{"files": [{path, size, sha256}]}` とは形が違うので、変換が要る。変換は「`profiles` から `phone-small` を選び、各 part の `bytes` を `size` に写す」である。

phone-small の parts の内訳:

- `store/layer_00.bin` 〜 `store/layer_39.bin`: 40 件、各 452,984,832 バイト
- `derived/resident_q4.dmres1.a603e898ddee.bin`: 1,135,001,600 バイト（単体で最大）
- `derived/router.linear_k2.q8.dmr1.efd45c78a56b.bin`: 68,091,904 バイト
- `embeddings.safetensors`: 1,017,119,224 バイト
- ほかに設定・トークナイザ類と `LICENSE`

トークナイザ類はセットに含まれる。`tokenizer.json`（12,807,982 バイト）、`tokenizer_config.json`、`chat_template.jinja` が phone-small の parts に入っており、別の取得元は要らない。`vocab.json` と `merges.txt` は phone-small の parts に入っていない。

ファイル内レジューム: `HubClient.downloadFile`（`HubClient+Files.swift` を実読）で Range ヘッダによる再開があるのは、HubCache の ETag フローの中だけである。当方の構成（`HubClient(cache: nil)`、ADR-052）では generic fallback の経路に入り、`resumeOffset` は 0 固定なので、ファイル内レジュームは効かない。そのため設計どおりファイル単位の再開（サイズが合うファイルは取り直さない）に留める。取り直しの最悪ケースは、最大の単体ファイルの 1,135,001,600 バイトである。

ファイル選択の食い違いと決定:

- 上の「取得元とファイル構成」と計画の段階 1 は、`HubModelDownloader.selectFiles(_:globs:)` に `globs + streamingGlobs` を渡して選ぶ想定だった。実リポジトリでは、この選択は phone-small のセットにならない。
  - `*.safetensors` が `resident.safetensors`（4,896,793,680 バイト）、`routers/*.safetensors`（8 件）、`draft/heads_lr_h2048.safetensors` まで拾う。
  - `*.bin` が `derived/resident_q8...bin`（2,091,827,200 バイト）を含む全 .bin を拾う。
  - `*.json` / `*.txt` が `results/router_training.json`、`check_output.txt`、`sha256.txt`、`store/meta.json` まで拾う。
  - 結果として、選択はリポジトリ全体（約 32.6 GB）に近くなる。
- 段階 1 では、ファイル選択をマニフェストの phone-small の parts の一覧そのもので行う。`moved-store.json` を最初に取得し、そこに載っている 49 件だけを取得する。
- 計画の段階 1 のテスト項目「`HubBigModelDownloader` のファイル選択が globs + streamingGlobs を使う」は、この方法のテストに置き換える。
- 既存の `HubModelDownloader.selectFiles(_:)` と MLX の DL は変更しない。

## 3a. テキスト層（`BigModeEngine` / `BigModeTextClient` / `BigModeRuntime`）

型の分担と段階 3a のテストは計画書の段階 3a に書いてある。この章には、実装の前提になる API と値を置く。章番号は既存の 4 章以降を動かさないために「3a」とした。

### 段階 3a で確定した値（2026-12-06）

計画の Task 3a-1 で確かめた結果である。先に読み方の注意を書く。

- 採用版の SDK のソース（AgentRunKit 6.1.0-pocket.1 の commit `9aa0b450e96b69aaa82077a5187930eb148fd54d`、swift-transformers 1.3.5 の commit `48473106a93b2d8dfb114b82f0628ebbb71734e7`、swift-jinja 2.5.2）は、この作業の環境から読めなかった。手元にチェックアウトが無く、取得の操作（git fetch、gh api、curl、Web 取得）がすべて許可されなかった。上流アプリと Hugging Face 上の `chat_template.jinja` も同じ理由で読めていない。ただし例外が 1 つある。swift-transformers の `Sources/Tokenizers/Tokenizer.swift` だけは、2026-12-06 にブラウザで GitHub のピン留めコミットのページを読んで確認した。その結果は下の「swift-transformers 1.3.5 の Tokenizers」に書いた。
- そのため、ここで「確定」と書くのは、CI で採用版に対してビルドが通っている当方のコードから分かることに限る。採用版の宣言そのものを読んだわけではないので、そこから分からないことは「未確認」と書き、値を推測で埋めていない。

#### AgentRunKit の `LLMClient`（CI でビルド済みの当方コードから分かる範囲）

出典: `App/PocketAgent/OnDevice/FoundationModelsTextClient.swift`（`FoundationModelsTextClient`）、`Packages/PocketAgentRuntime/Tests/PocketAgentRuntimeTests/ScriptedTextClient.swift`（`ScriptedTextClient`）。どちらも 6.1.0-pocket.1 に対して CI でビルドが通っている。

- 次の 3 つを実装すれば `LLMClient` に適合できる（両方の型が、この 3 つだけで適合している）。
  - `var providerIdentifier: ProviderIdentifier`
  - `func generate(messages: [ChatMessage], tools: [ToolDefinition], responseFormat: ResponseFormat?, requestContext: RequestContext?) async throws -> AssistantMessage`
  - `func stream(messages: [ChatMessage], tools: [ToolDefinition], requestContext: RequestContext?) -> AsyncThrowingStream<StreamDelta, Error>`
- ほかの要求や既定実装の有無、`LLMClient` が `Sendable` を継承しているかは未確認である。既存の 2 つの適合型はどちらも `Sendable` として扱える形（`Sendable` なメンバーだけの struct と、`@unchecked Sendable` の class）なので、`BigModeTextClient` も `Sendable` にする。
- `ChatMessage` のケースは `.system(String)`、`.user(String)`、`.assistant(AssistantMessage)`、`.userMultimodal`、`.tool` の 5 つ。`FoundationModelsTextClient.split` が `default` 無しの `switch` でこの 5 つを扱い、ビルドが通っている。`.assistant` の本文は `AssistantMessage.content`。
- `AssistantMessage(content: String)` で応答を作れる。
- `StreamDelta` には `.content(String)` と `.finished(usage:)` がある。`usage` に `nil` を渡せる（`FoundationModelsTextClient.stream`）。ほかのケースは未確認。
- `RequestContext(extraFields: [String: JSONValue])` で作り、`requestContext?.extraFields` で読む。`JSONValue` には `.int` と `.double` がある（`LocalGeneration.requestContext`、`OnDeviceGeneration.from`）。
- `ProviderIdentifier` には `.foundationModels` と `.custom(String)` がある。`BigModeTextClient` は `.custom` を使う（文字列は 3a-3 で決める）。

`JournalAssistant` の使い方（出典: `Packages/PocketAgentRuntime/Sources/PocketAgentRuntime/JournalAssistant.swift` の `summarize`、`LocalGeneration.swift` の `LocalGeneration` と `StreamBridge.contentOnly`）:

- 要約は `stream` だけを使う。`generate` は呼ばない。
- メッセージは `.system(JournalPrompts.summarySystem)` と `.user(JournalPrompts.summaryUser(...))` の 2 件で、`tools` は常に `[]`。
- `requestContext` は `LocalGeneration.requestContext(maxTokens: 512)`。`extraFields` は `temperature` 0.7、`top_p` 0.8、`max_tokens` 512、`repetition_penalty` 1.1。
- 出力は `StreamBridge.contentOnly` を通り、`.content` の文字列だけが下流へ流れる。`.finished` や他のケースは捨てられる。

`FoundationModelsTextClient` の適合の仕方:

- ストリーミングの形: `stream` は `AsyncThrowingStream` の中で `Task`（pump）を起こし、累積スナップショットとの差分を `.content(差分)` で流す。差分が空なら流さない。最後に `.finished(usage: nil)` を流して `finish()` する。
- キャンセル: `continuation.onTermination = { _ in pump.cancel() }`。`StreamBridge.contentOnly` も同じ形なので、要約の利用者がストリームを捨てると、`contentOnly` の pump が取り消され、上流の反復が終わり、上流の `onTermination` で生成の pump も取り消される。
- エラー: 型を限定せず、下位（FoundationModels）のエラーをそのまま `finish(throwing:)` で投げる。`JournalAssistant` と `StreamBridge` も型を見ずに流す。
- 生成の設定: `OnDeviceGeneration.from` が `extraFields` から `max_tokens` と `temperature` だけを読み、`top_p` と `repetition_penalty` は FoundationModels に対応する設定が無いので捨てている。
- `tools` は無視している（ツールを渡す呼び出し元が無い）。

`BigModeTextClient` に引き継ぐこと:

- 上と同じ pump と `onTermination` の形にする。dmeng の 1 トークン生成は同期の C 呼び出しで途中では止められないので、生成ループはトークンごとに `Task.isCancelled` を見て抜ける。止められるのは「次のトークンを作らない」ところまでである。
- エラーは独自の enum で投げてよい（`LLMClient` 側で型の制約は見当たらない）。エラーの文言に本文やファイルパスを入れない（7 章）。
- `tools` が空でなければ、エンジンを呼ばずにエラーにする（計画のテスト項目どおり。`FoundationModelsTextClient` は無視しているが、大物モードではツールを扱わないことを明示する）。
- `generate` は `stream` を最後まで読んでつないだ文字列を `AssistantMessage(content:)` で返せば足りる。`JournalAssistant` は呼ばない。
- `extraFields` は `LocalGeneration` と同じキーで読み、`JournalAssistant` は変えない。
- AgentRunKit の `ContentOnlyTerminatingClient`（package 可視）は `Agent.run` の終了判定にだけ効く（`docs/superpowers/specs/2026-10-18-phase0-5-model-adapters-design.md` の SDK 調査結果）。`JournalAssistant` は `Agent` を通らないので、大物モードでは関係しない。

#### swift-transformers 1.3.5 の Tokenizers

出典: 採用版の commit `48473106a93b2d8dfb114b82f0628ebbb71734e7` の `Sources/Tokenizers/Tokenizer.swift` を 2026-12-06 にブラウザで読んだ。`AutoTokenizer.swift` や `ChatTemplate.swift` という独立ファイルは無く、以下はすべて `Tokenizer.swift` 内の定義である。アプリのターゲットは既に `swift-transformers` の `Tokenizers` プロダクトをリンクしている（`project.yml` の `PocketAgent` の依存）。`MLXRuntime.swift` に `import Tokenizers` があり、ビルドが通っている。`project.yml` と `App/Package.resolved` は変えずに使える。
- MLX の経路は Tokenizers を直接呼ばず、mlx-swift-lm の `loadModelContainer(from: directory, using: #huggingFaceTokenizerLoader())` 経由でローカルのディレクトリから読んでいる（`MLXRuntime.swift`）。このマクロの中身は読んでいない。
- ローカルフォルダからの読み込み: `AutoTokenizer.from(modelFolder: URL, hubApi: HubApi = .shared, strict: Bool = true) async throws -> Tokenizer`。doc コメントに hubApi はローカル読み込みでは未使用と明記されており、通信を伴う設計ではない。同期・設定直渡し用に `from(tokenizerConfig: Config, tokenizerData: Config, strict: Bool = true) throws -> Tokenizer`（非 async、通信なし）もある。Hub からの取得用（通信あり）とは別物で、`from(pretrained: String, ...)` はダウンロードする。
- チャットテンプレートの適用: `applyChatTemplate` はすべて `throws -> [Int]`（このコミットでは String を返す版は無い）。主なオーバーロードは `applyChatTemplate(messages: [Message])`（`addGenerationPrompt: true` で委譲）、`applyChatTemplate(messages:tools:)`、`applyChatTemplate(messages:tools:additionalContext:)`、フルコントロール版 `applyChatTemplate(messages:chatTemplate:addGenerationPrompt:truncation:maxLength:tools:additionalContext:)`。`Message = [String: any Sendable]`、`ToolSpec = [String: any Sendable]`。
- テンプレートの指定: `ChatTemplateArgument` は `.literal(String)`（Jinja 文字列そのもの）と `.name(String)`（`tokenizer_config` に複数テンプレートがある場合の名前）の 2 ケース。`.default` は無い。`chatTemplate` を省略（nil）すると `tokenizer_config` から読む。`chat_template.jinja` を読むかと `tokenizer_config.json` の `chat_template` との優先順は、ソースの読み取りでは未確認のまま（`tokenizer_config` から読むことは分かるが、parts に含まれる `chat_template.jinja` との関係は不明）。
- テンプレート変数（`enable_thinking` など）: 専用の引数や専用ケースは無く、`Tokenizer.swift` 内に `enable_thinking` という文字列も無い。渡す経路は `additionalContext: [String: any Sendable]?` で、実装は `["messages": messages, "add_generation_prompt": addGenerationPrompt, "tools": tools]` に `additionalContext` をマージして Jinja テンプレートを描画する。したがって `additionalContext: ["enable_thinking": false]` のように任意の変数を渡せる設計である（テンプレート側がその変数を参照することが前提）。Qwen3.6 のテンプレートが実際に `enable_thinking` を参照するかは、`chat_template.jinja` を読めていないので未確認。
- EOS のトークン ID: `Tokenizer` / `TokenizingModel` プロトコルに `var eosToken: String?` と `var eosTokenId: Int?` がある（`PreTrainedTokenizer` は `model` へ委譲）。未設定時は nil。代替手段は `convertTokenToId(_ token: String) -> Int?`。`bosToken` / `bosTokenId`、`unknownToken` / `unknownTokenId` も同様のプロパティ対がある。`hasChatTemplate: Bool` もある。
- `Tokenizer` プロトコルは `Sendable` を継承している（`public protocol Tokenizer: Sendable`）。

#### 上流アプリのサンプリング既定値と停止条件

- 上流アプリ（MovedStore、`apps/ios/`）のソースは手元に無い。スパイク S3 ではクローンして読んだが、リポジトリの URL とコミットは記録されておらず（1 章「上流の追随方針」）、クローンも残っていない。
- `chat_template.jinja` は phone-small の parts に含まれる（3 章「段階 1 で確定した値」）が、この作業では取得できず、中身を読んでいない。Qwen3.6 の既定（`generation_config.json` など）も読めていない。
- そのため、temperature・top-p・top-k・repetition penalty の上流の既定値、終了トークン（ID と文字列）、最大トークン数の上流の既定は、すべて未確認である。dmeng の `stepSample` がどのサンプリング設定を受けるかも未確認（S3 で分かっているのは関数名だけ）。
- 当方のコードで分かっている値は、日誌の要約が今の端末内モデルに渡している `LocalGeneration` の値（上記）だけである。これは当方の値で、上流や Qwen3.6 の既定ではない。

#### 3a-2・3a-3 での扱い

- `BigModeTextClient` は、プロンプトの組み立て（チャットテンプレートとトークナイズ）と終了トークンの判定を、注入する小さなプロトコルの向こうに置く。3a-2 のテストは計画どおり偽のプロンプト構築と偽のエンジンで書く（Tokenizers の API は上記のとおり確認済みだが、テストは抽象の契約で書く）。
- Tokenizers を使う具象の組み立て役は、3a-3 で書く。API は上記のとおり 2026-12-06 に確認済みで、3b への先送りは要らない。具象の組み立て役は `AutoTokenizer.from(modelFolder:)` で読み、`applyChatTemplate`（`additionalContext` に `enable_thinking` を渡す）と `eosTokenId` を使う。`chat_template.jinja` を読めていないので、テンプレートが `enable_thinking` を実際に参照するかは実機の確認の束で見る。
- 停止条件は 2 つとし、どちらも 3a-2 のテストで確かめる。1 つは `extraFields` の `max_tokens`、もう 1 つは組み立て役が返す終了トークン ID の集合である。実際の ID はテストに書かない。
- サンプリングは、上流の既定を読むまでは `extraFields`（`temperature`、`top_p`、`repetition_penalty`）をエンジンへ渡すだけにする。`stepSample` が受けない設定は `OnDeviceGeneration` と同じく捨て、捨てたことをコメントに書く。値そのものを大物モード用に変えるのは、上流の既定を読んでからにする。
- thinking は、`additionalContext: ["enable_thinking": false]` でテンプレートへ渡せることは確認済みだが、Qwen3.6 のテンプレートがその変数を参照するかは未確認なので、出力から `<think>…</think>` を取り除く処理を必ず入れる（計画のテスト項目）。thinking が `max_tokens` の 512 を使い切る恐れ（`docs/decisions.md` の Qwen3 1.7B の見送り理由と同じ現象）があるかも未確認で、実機の確認の束で見る。

## 4. increased-memory-limit entitlement

- 上流アプリは `com.apple.developer.kernel.increased-memory-limit` を device ビルドだけで使っており、phone-small の iPhone 15 Plus 実測 2.9GB はこの entitlement がある前提の値である（S3）。当方も足す。
- 現在の `project.yml` には entitlements の指定が無い（`.entitlements` ファイルも無い）。次の形で足す。

```yaml
targets:
  PocketAgent:
    entitlements:
      path: App/PocketAgent.entitlements
      properties:
        com.apple.developer.kernel.increased-memory-limit: true
    settings:
      base:
        # Device only, like upstream: simulator builds sign without it.
        CODE_SIGN_ENTITLEMENTS: ""
        "CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]": App/PocketAgent.entitlements
```

  XcodeGen の `entitlements` はファイルを生成し `CODE_SIGN_ENTITLEMENTS` を設定する。上流に合わせて device だけに効かせるため、SDK 条件つきの設定で上書きする。この組み合わせで XcodeGen が意図どおりの設定を出すかは未確認で、段階 6 で Codemagic の署名つきビルドのログで確かめる。

- CI の device ビルドは `CODE_SIGNING_ALLOWED=NO` なので、entitlement が署名に入るかは CI では確かめられない。確かめられるのは Codemagic の署名つきビルドからである。
- App ID でこの capability を有効にする必要があるか、Codemagic の自動署名がプロビジョニングプロファイルに含めてくれるかは未確認。必要なら Apple Developer の画面での所有者作業になる。プロファイルに無い entitlement を足すと TestFlight のビルド全体が署名で落ち、文字起こしの配信まで止まる。そのため entitlement を `project.yml` に足すのは、所有者の確認が済んだ後の段階 6 に回す。
- iPhone 15（無印）でこの entitlement が使えるか、上限がいくつになるかは未確認のままである。

## 5. モデル選択 UI と大物モードの位置づけ

### 登録は別型で持つ

大物モードのモデルは `MLXModelRegistry.all` に混ぜず、PLaMo（`PlamoModel` / `PlamoModelStore`）の前例どおり `BigModel` / `BigModelStore` という別型で持つ。混ぜない理由は次のとおり。

- `MLXModelStore.refresh()` や設定画面の `ForEach(MLXModelRegistry.all)` が大物モードを MLX のモデルとして扱い、`MLXModelLoader`（mlx-swift-lm）でロードしようとしてしまう。
- 取得するファイル（`streamingGlobs`）、照合（マニフェスト）、状態（`verifying`）が MLX と違う。

### 選択の仕組み

`ModelChoice`（Core の `ModelSelection.swift`。設定値は `Settings/ModelSettings.swift` の `ModelSettings.choice` が UserDefaults に持つ）に `case bigLocal` を足す。表示名は「大物モード（端末内）」、`isLocal` は true。既定値（`ModelSettings.defaultChoice = .mlxLocal`）は変えない。

`ModelChoice` はチャットと記録の両方が読む設定なので、`bigLocal` を選んだときの各機能の行き先を次のように決める。

| 機能 | `bigLocal` 選択時の行き先 | 表示 |
|---|---|---|
| 日誌の要約（`JournalAssistant.summarize`） | 大物モード | 使えないときは理由を出し、要約しない（下記） |
| 会議の要点（`updateMeetingNotes`） | ダウンロードモデル（`mlxLocal`） | 会議画面に「会議の要点はダウンロードモデルで作ります」を常に出す |
| チャット・日誌への質問 | ダウンロードモデル（`mlxLocal`） | チャット画面に「チャットはダウンロードモデルで答えます」を常に出す |

会議とチャットをダウンロードモデルに回すのは、失敗時のフォールバックではなく、大物モードの対象外の用途についての決まった行き先である。会議の要点は録音中に作るので、排他の制約で大物モードは使えない。チャットは対象外と決めている（ADR-055）。行き先は画面に常に出す。

Core の `JournalBackend` に `case bigLocal` を足し、`JournalModelRule.backend` は `bigLocal` の選択を日誌の要約については `bigLocal` に、会議の要点については `mlxLocal` に解決する（要約と要点で入口を分ける）。`ModelBackendResolver` は `bigLocal` を `mlxLocal` と同じく自分では扱わない（Claude の鍵を読まない）。

### 使えないときは黙って小モデルに替えない

日誌の要約で大物モードが使えないとき（未 DL、照合中、ロード中、ロード失敗、メモリ不足で解放済み、録音・文字起こし中、シミュレータ、このビルドに dmeng が無い）は、ダウンロードモデルへ切り替えず、理由を表示して要約しない。原文の保存はモデルに依存しない（`JournalCaptureSession` の現行どおり）。ADR-050 の `TranslationEngineResolver`（選んだエンジンが使えないときに他方へ黙って切り替えない）と同じ考え方である。

理由の文言は既存の `ModelUnavailableReason` を使い、足りないものだけ足す。

- 未 DL: `.modelNotDownloaded`
- 照合中: `.modelNotReady`
- ロード中: `.modelLoading`
- メモリ不足で解放済み: `.unloadedForMemory`
- シミュレータ: `.simulatorUnsupported`
- 録音・文字起こし中: 新設 `.transcriptionInProgress`（文言案「録音・文字起こし中は大物モードを使えません。終わってから要約してください」）
- このビルドに dmeng が無い: `.unknown("このビルドでは大物モードを使えません")`

既存の `JournalModelAccess.usesDownloadedInsteadOfApple`（Apple が使えないときにダウンロードモデルを使い、注記を出す）は Apple の選択についての現行の決まりで、大物モードには当てはめない。

### 入口と説明の置き場所

- 入口は設定タブの「ローカル（端末内）」節に置く。ダウンロードモデルの一覧の下に「大物モード（日誌の要約用）」の小見出しと 1 行を足し、選択、DL、進捗、キャンセル、削除をそこで行う。MLX の詳細画面（`MLXModelsView`）には入れない。
- 未 DL の間は選べない（行を無効にし、DL の操作だけを出す）。DL 後に削除した場合は選択が `bigLocal` のまま残り、日誌の画面で `.modelNotDownloaded` と設定への導線を出す（MLX の現行と同じ）。
- DL の確認ダイアログに出すもの: サイズ（約 20.4 GB）、必要な空き容量（約 30.5 GB）、モバイル通信時は Wi-Fi を勧めること、アプリを前面に出している間だけ進むこと、使える用途は日誌の要約だけでチャットと会議の要点には使わないこと、録音・文字起こし中は使えないこと、モデルのライセンス名。ライセンス名（Qwen3.6 の重みのライセンス）は未確認で、段階 1 でリポジトリのモデルカードから確定する。
- 節のフッターに、大物モードも端末内で処理し外へ送らないことと、ダウンロードの時だけ通信することを書く。

## 6. 排他とメモリ

### 録音・文字起こし中は大物モードを起動しない

`SpeechCapture` はビュー（`JournalView`、`ChatView`、`MLXValidationView`、`BilingualGateSection`）ごとに `@State` で作られ、会議は `MeetingSession` が `makeSource` で作る。アプリ全体で「いま文字起こしが動いているか」を持つ場所が無い。

そこで、アプリに 1 つの `TranscriptionActivity`（`@MainActor @Observable`。`PocketAgentApp` が作って環境に渡す）を置き、判定はここだけで行う。

- `SpeechCapture` は状態が `preparing` / `recording` / `finishing` に入ったときに登録し、`idle` / `failed` に戻ったときに外す。会議も日誌も音声入力も `SpeechCapture` を通るので、これで全部を拾える。`TranscriptionAutoChecker`（検証画面の自動チェック）が `SpeechCapture` を通らずに SpeechAnalyzer を動かしている場合は、同じ登録を足す。
- 大物モードのランタイムは、ロードの前に `TranscriptionActivity.isActive` を見て、動いていればロードせず `.transcriptionInProgress` を返す。
- 大物モードが動いている間に文字起こしが始まったら、大物モードの生成を止めてアンロードする。守るのは舵である文字起こしの方で、大物モードの仕事は捨ててよい（ADR-054 の設計制約の理由そのもの）。止めた要約は、`JournalCaptureSession.stopSummary` と同じく途中まで書けた分を残す。

### 大物モードに入るときは MLX 側をアンロードする

- 大物モードのロードを始める前に `MLXRuntime.unload()` を呼ぶ（状態は `idle` になり、`unloadedForMemory` にはしない）。MLX のモデルは必要になった画面が `JournalModelAccess.client` で読み込み直す（現行の遅延ロード）。
- PLaMo は 1 回ごとに「ロード→生成→解放」で常駐しない（ADR-051）。会議中にしか使わず、会議中は大物モードが動かないので、重ならない。
- Apple Foundation Models のモデルはシステムが持つので、当方からは触らない。
- 大物モードのランタイム（`BigModeRuntime`）は `MLXRuntime` と同じく、ロード済みのエンジンを高々 1 つ持つ。アプリが前面を離れたら生成を止める（`StopsJournalGeneration` と同じ扱い。バックグラウンドの GPU 処理は拒否されうる）。

### メモリ警告時の縮小順序

`BigModeRuntime` は `UIApplication.didReceiveMemoryWarningNotification` を受ける。

1. 1 回目の警告では、dmeng のキャッシュを縮める（C API の `dm_set_cache_bytes`）。アプリ側から触れることは S3 で確認済みで、実際にどれだけメモリが減るかは未確認。縮める量は段階 3 で上流アプリの使い方を読んで決め、本書に追記する。
2. 縮めた後にもう一度警告が来たら、生成を止めてアンロードし、状態を `unloadedForMemory` にする（`MLXRuntime.handleMemoryWarning` と同じ）。途中まで書けた要約は残す。

縮小の順序と効果は実機でしか分からない。実機確認の束では、20GB 級のモデルで要約を 1 回走らせてアプリが落ちないことだけを見る（計画の段階 6）。

## 7. 失敗時の非干渉

大物モードの失敗は大物モードの中に閉じ込め、既定モデルと既存機能（文字起こし、日誌の通常経路、会議、チャット）に影響させない。

- DL の失敗・キャンセル・照合の失敗: `BigModelStore` の状態が `failed` / `notDownloaded` になるだけで、`MLXModelStore` と `PlamoModelStore` の状態とファイルには触らない。他のストアの DL を止めるのは「同時に始めない」ことだけで、走っている DL を止めることはしない。
- エンジンの初期化失敗・生成中の失敗: `BigModeRuntime` の状態が `failed` になり、日誌の要約は `JournalCaptureSession.summaryFailedText`（原文のまま保存できる）で終わる。`MLXRuntime` の状態は変えない。
- dmeng がビルドに無い・シミュレータ: 大物モードを選べない理由として表示するだけで、他の経路の可用性判定には入れない。
- 録音との衝突: 6 章のとおり、譲るのは常に大物モード。
- 失敗の文言とログは、件数・字数・所要時間だけにし、本文やファイルパスを載せない（ADR-026、ADR-053。`ManifestModelVerifier.ManifestError` の現行の方針と同じ）。
- entitlement の追加でプロファイルが合わずに署名が落ちると、ビルド全体が止まる。4 章のとおり、所有者の確認の後に回す。

## 8. 金庫との関係（通信とログ）

- 端末外への経路は増えない。大物モードの通信は、ユーザーが明示的に始める Hugging Face からのモデル取得だけで、既存の MLX・PLaMo の取得と同じ経路・同じ規律である（要件 0.1 の「モデルの取得」）。
- エンジンが通信しないことは、ビルドスクリプトの grep（1 章）で追随のたびに確かめる。`NetworkIsolationTests` に、大物モードを選んだ日誌の要約（偽のエンジン）で `URLSession.shared` への要求が 0 件であることを足す。URLSession より下のソケットは、このテストでは確かめられない（ADR-053 と同じ限界）。
- 日誌の本文・要約は SwiftData と下書きストアに置き、エンジンには書かせない（3 章）。

## 9. テスト方針

段階ごとのテストは計画書に書く。共通の線引きは ADR-051 と同じである。

- CI で保証するもの: ストアの意味論（偽の取得器）、マニフェスト照合、容量判定、テキスト層（偽のエンジン）、ランタイムの状態遷移と排他、選択の解決、両スライスのコンパイルとリンク、モデルファイルが無い・壊れているときのエラー。
- CI でしないもの: 20GB の DL、実モデルでの推論。実モデルがある場合だけ走る統合テスト（実機・手元用、CI では素通り）を用意する。
- 実機の確認は最後に 1 回分だけ束ねる（要件 0.4）。

## 10. 未確認事項

この設計に関わるものを、ADR-054・スパイク結果の文書と本書の検討から抜き書きする。

- 検討書 `docs/moe-streaming-study-2026-12-05.md` がリポジトリに無い。検討書 9 章の未確認事項の一覧は直接は読めていない。
- iPhone 15（無印）と iPhone 17e での実測（速度、メモリ、Jetsam）。一切行っていない。
- increased-memory-limit entitlement が iPhone 15（無印）で使えるか、上限はいくつか。App ID での有効化が要るか、Codemagic の自動署名で入るか。
- prefill の速度と出力の質（Mac での実行もしていない）。日誌の長い本文を入れたときに実用的な時間で終わるか。
- `HubClient.downloadFile` のファイル内レジュームの可否と、1 ファイルの最大サイズ。
  - 段階 1 で確定（3 章）。
- 18〜21GB 級の DL の App Store 審査上の扱い。
- 所有者の端末の空き容量（必要量は約 30.5 GB）。
- phone-small の Hugging Face リポジトリ ID、revision、マニフェストのファイル名と形式、トークナイザ類が含まれるか、重みのライセンス名。
  - 段階 1 で確定（3 章）。
- dmeng の上流リポジトリの URL、ピンにするコミット、タグの有無。CMake の成果物の形（静的ライブラリの本数、Metal シェーダが別ファイルか）。
- 同梱の `Dmeng.swift` が Swift 6 の strict concurrency で通るか。
- Qwen3.6 のチャットテンプレートで thinking を切れるか（`MLXModelRegistry` の Qwen3 1.7B にも「thinking 無効化が未確認」の注記がある）。
  - 段階 3a で渡し方は確定（3a 章）。`additionalContext: ["enable_thinking": false]` で渡せる。テンプレートがその変数を実際に参照するかは、`chat_template.jinja` を読めていないので未確認。
- 採用版の `LLMClient` の宣言全体、上流アプリのサンプリング既定値と停止条件（段階 3a でソースを読めなかった。3a 章）。swift-transformers 1.3.5 の Tokenizers の API（ローカル読み込み、チャットテンプレート、テンプレート変数、EOS）は 2026-12-06 に確認済み（3a 章）。
- `dm_set_cache_bytes` で縮めたときの実際のメモリの減り方と、メモリ警告時の挙動。
- `.dmeng/` の大きさと、`DiskSpaceRule` の余裕に収まるか。
- 20GB 全体の SHA-256 照合にかかる時間。
- SpeechAnalyzer と大物モードを同時に動かしたときのメモリ競合（排他で避ける設計にしたので、確かめる予定も無い）。
- 初回ビルドの所要時間（GitHub Actions の 90 分、Codemagic の 90 分に収まるか）。
- `unsafeFlags` を含むパッケージをローカルパッケージとして使えるか（退路 (b) を取るときだけ要る）。

## 影響範囲

- 追加: `App/PocketAgent/BigMode/`（`BigModel`、`BigModelStore`、`HubBigModelDownloader`、`BigModeEngine`、`BigModeTextClient`、`BigModeRuntime`、`DmengBigModeEngine`、写した `DmengKit/Dmeng.swift`）、`App/PocketAgent/Speech/TranscriptionActivity.swift`、`ci/build-dmeng-xcframework.sh`、`App/PocketAgent.entitlements`（段階 6）、各テスト。
- 変更: Core の `ModelChoice`・`ModelUnavailableReason`・`JournalBackend`・`JournalModelRule`、`SpeechCapture`（活動の登録）、`JournalModelAccess`、`SettingsView`、`ChatView` と `MeetingView`（行き先の表示）、`PocketAgentApp`（ストア・ランタイム・活動の生成）、`project.yml`、`App/Package.resolved`（SwiftletCore の撤去）、`codemagic.yaml`、`.github/workflows/ios-ci.yml`（所有者作業）、ADR-055、`docs/phase0-checklist.md`。
- 変更なし: 既定モデル、MLX の DL とロード、PLaMo の経路、文字起こしの経路（活動の登録を足すだけで、認識と確定処理は変えない）。
