# chibi-tts iOS 組み込みスパイク（2026-12-20）

オーナー指示「iOSに入るかスパイクを回して」（2026-12-20）に基づく実現可能性調査。
対象は simulacra-inc の chibi-tts / chibi-yomi / chibi-runtime（Apache-2.0）。
狙いは、ポケット執事の音声を Irodori TTS v5（モデル 1.65GB・メモリ約 0.9GiB、
iPhone 15 でメモリ警告）から chibi-tts（合計約 10MB・メモリ約 21MB）へ置き換え、
Gemma 4 E2B との同時実行や大物モード（35B）との同居を軽くすること。
金庫方針（端末内完結）は前提とする。本書はソース実読による調査であり、実装には着手していない。

参照：

- 解説記事 https://nyosegawa.com/posts/chibi-tts-and-chibi-yomi/
- https://github.com/simulacra-inc/chibi-runtime
- https://github.com/simulacra-inc/chibi-tts
- https://github.com/simulacra-inc/chibi-yomi

## 結論

**入る（条件付き）。推奨経路は (a) Rust 静的ライブラリ → XCFramework（dmeng と同型）。**

条件は2つ。CI で `aarch64-apple-ios` / `aarch64-apple-ios-sim` 向けビルドが通ることの実証と、
`ios-ci.yml` へのステップ追加（オーナーの Web UI 作業がもう1回要る）である。

決め手は次の3点。

1. **ランタイムがネイティブ前提でも書かれている。** 依存はほぼ無く（core は依存ゼロ）、
   wasm-bindgen は wasm32 のときだけ入る。SIMD 組み込み関数はすべて wasm32 限定で
   スカラーフォールバックが併記され、上流自身がネイティブビルドと PyTorch の出力を
   比較する check 例を持っている。iOS 向けは「移植」ではなく「ターゲット追加と薄い FFI」の話になる。
2. **モデルが小さく、既存の型に乗る。** GGUF int4 で合計約 10.06MB、revision と SHA-256 は
   上流 catalog がピン留め済み。アプリ同梱でも、既存のマニフェスト照合つきダウンロードでもよい。
3. **API の形が既存の検証画面と噛み合う。** 合成は発話まるごと一括（ストリーミングなし）だが、
   文単位に分けて順に再生する形は GemmaIrodoriValidationRun の文キュー
   （合成待ち→合成中→再生中）とそのまま対応する。

## 根拠

### ランタイム構造（chibi-runtime 実読）

- Rust ワークスペース。クレートは core / tts / yomi / asr / llm で、使うのは core・tts・yomi。
  edition 2024（Rust 1.85 以上が要る）。core+tts+yomi で約 3,900 行。
- chibi-core（GGUF 読み込み・重み展開・SIMD カーネル）は依存ゼロ。
  tts は chibi-core のみ、yomi は chibi-core + serde_json（純 Rust）。
  wasm-bindgen は `cfg(target_arch = "wasm32")` のときだけ依存に入る。
  iOS で詰まる依存は見当たらない。
- C API は無い。web.rs（各約85行）が wasm-bindgen の薄いラッパで、その下は公開 Rust API
  （`gguf::read(bytes)` → `Model::new(&file)` → `synthesize(...)` / `read(...)`）。
  ネイティブでは同等の C FFI シムを自前で書く。規模は小さい。
- SIMD 組み込み関数はすべて wasm32（simd128 / relaxed-simd）限定で、スカラーフォールバックが
  併記されている。ネイティブビルドは上流の想定内で、各クレートに check 例
  （`cargo run --release -p chibi-tts --example check-tts`）があり、ネイティブビルドと
  PyTorch の出力を比較している。integer.rs のコメントにも「native と relaxed SIMD の
  ビルドは同じビット列になる」とある。aarch64 ではスカラー経路＋自動ベクトル化になる。
- スレッドは使わない（単スレッド。thread_local はモデル配置用の会計のみ）。
  呼び出し側で直列化すれば足りる。
- core/memory.rs に計数用グローバルアロケータ（System ラッパ）がある。
  Rust 静的ライブラリが1本なら問題ないが、将来別の Rust ライブラリを足すと競合しうる。
- `Model<'a>` は GGUF バイト列を借用する。FFI シム側でバイト列を所有し寿命を延ばす
  定型処理が要る（web.rs も `Model<'static>` として扱っている）。

### モデルファイル

- GGUF（int4）。Hugging Face の simulacra-inc/chibi-tts / chibi-yomi にあり、
  chibi-runtime の catalog が revision・サイズ・SHA-256 をピン留めしている。
  - chibi-tts-int4.gguf：3,100,096 バイト
    （revision `f1d97065f3bd87586e2af41aef24e9acc8569c95`）
  - chibi-yomi-int4.gguf：6,764,960 バイト
    （revision `d76d99c3c193db5bdd3086cb1723e80fb70749fd`）
  - words.tsv（英単語辞書）：193,974 バイト
  - 合計約 10.06MB。アプリ同梱でも、既存のマニフェスト照合つきダウンロードでもよい大きさ。
- 声は yamato / mio の2つが1ファイルに入り、インデックスで切り替える。
  追加の声は fine-tuning 済みの別 GGUF（約 3MB）を差し替える形になる
  （10〜30秒の録音から、教師モデル Irodori に700文読ませて蒸留。解説記事記載）。
  相棒の声を作る場合もこの経路で、アプリ側はファイル差し替えで済む。

### API の形と既存コードとの接続

- yomi：テキスト → 読み・アクセント（layer1：symbols + pitch 0〜3）。
- その先の前処理（記号列→ids/stress、母音無声化 devoice-v2、文分割、長文の分割）は
  js/frontend.js（245行、Python 実装 chibi_tts.text の移植）にある。
  ネイティブでは Swift か Rust シムへ移植が要る。小さいが正確さが要る部分で、
  上流のテストベクタ（test/layer1.json 等）が照合に使える見込み。
- tts：`synthesize(ids, stress, voice, speed, pitch_shift, pitch_range, seed)` →
  f32 サンプル列（24kHz、発話まるごと一括）＋トークンごとの durations。
  ストリーミング合成は無い。文単位に分けて順に再生する形は、既存の検証画面
  （GemmaIrodoriValidationRun の文キュー）と噛み合う。
  24kHz の f32 サンプル列は AVAudioEngine 系の再生にそのまま渡せる形である。
- エラーは全体を通して `Result<_, String>`。FFI では文字列を返して Swift 側で扱う。
- 速度の公表値：Apple M5 の Chrome 1スレッドで RTFx 57〜61（relaxed SIMD）、
  弱い VM CPU で約11。iPhone 15（A16）での実測は無い。ネイティブはスカラー経路に
  なるため実機速度は未確認だが、RTFx 11 でも文単位再生には十分な余裕がある。

## 組み込み経路の比較

### (a) Rust 静的ライブラリ → XCFramework（推奨）

dmeng / llama と同型の経路。`ci/build-chibi-xcframework.sh` を新規作成し、
上流をピン留めして `aarch64-apple-ios` と `aarch64-apple-ios-sim` の静的ライブラリを
作り、XCFramework に束ねる。FFI シム（extern "C"）は上流クレートを依存に持つ
小さな自前クレートとして置く。

- `ios-ci.yml` にキャッシュ復元＋ビルドの2ステップ追加が要る。
  ワークフローファイルはエージェント側で変更できないため、**オーナーの Web UI 作業が
  もう1回要る**（dmeng のときと同じ形。貼り付け文はこちらで用意する）。
  `codemagic.yaml` への同等追加はエージェント側で行える。
- CI ランナー（xcode-27）に Rust ツールチェーンが入っているかは未確認。
  無ければスクリプト内で rustup 導入＋ターゲット追加を行い、`~/.rustup` / `~/.cargo` を
  キャッシュする。ピンはスクリプト冒頭に置き、キャッシュキーはスクリプトのハッシュとする
  （dmeng と同じ約束にし、ピン更新でワークフロー変更が要らない形にする）。
- 工数感：ビルドスクリプト半日〜1日、FFI シム＋Swift ラッパ＋前処理移植で1〜2日、
  テスト込み。最初の山場は CI での iOS ターゲットビルド実証である。

### (b) WKWebView + WASM（不推奨）

ビルド変更は不要だが、JS ブリッジ、WebView 内 WASM の実行制約、約10MB＋wasm の
オフライン同梱、ライフサイクルの扱いが重い。金庫方針（端末内完結）は満たせるが、
ネイティブ経路が素直に開いている以上、選ぶ理由が無い。

### (c) Swift 再実装（不採用）

約3,900行の Rust（int4 カーネル含む）の移植で数週間級になり、上流追随も壊れる。

## ライセンス

- chibi-runtime / chibi-tts / chibi-yomi のコードは Apache-2.0。
  Hugging Face の重みも `license: apache-2.0`。
- M5（販売前権利確認）への追加項目：
  - chibi 一式の帰属表示（NOTICE）。
  - 教師モデル Irodori-TTS の合成音声から蒸留した重みである点について、
    Irodori 側ライセンスに蒸留物への追加条件が無いかの確認。

## 未確認事項

- `aarch64-apple-ios` / `aarch64-apple-ios-sim` での実ビルド。
  このスパイクはソース実読のみで、コンパイル検証はしていない。最終確認は CI で行う。
- iPhone 15 実機での速度・メモリ・声の質。声の判定はオーナーの耳で行う
  （落ち着いた読み上げのみで、感情表現とゼロショット・クローンは無い）。
- xcode-27 ランナーに Rust ツールチェーンが入っているか。
- 相棒の声を追加する場合の制作コスト（録音→蒸留→GGUF 化の実作業量）。

## 次の手順（実装に進む場合）

1. `ci/build-chibi-xcframework.sh` と FFI シムの最小形を用意し、作業枝に push する
   （この時点ではどこからも呼ばれず、CI はグリーンのまま）。
2. オーナーが同じ作業枝へ `ios-ci.yml` の2ステップを Web UI で適用する。
   PR の CI で iOS ターゲットビルドを初めて実証する。失敗しても壊れるのは作業枝だけである。
3. ビルドが通ったら project.yml へリンクし、リンク確認テストと
   前処理移植の照合テスト（上流ベクタ使用）を足す。
4. Swift ラッパを検証画面へ接続し、Gemma との同時実行でメモリと速度を測る。
   声の質は実機でオーナーが判定する。
