# ストレージ・ストリーミング型 MoE ランタイム組み込み 実現可能性検討書

- 日付: 2026-12-05
- 対象: ポケット執事（iOS、beesan82/pocket-agent-ios）
- 種別: 検討のみ（実装なし）
- 根拠: 検討時に収集・検証した材料のみ（出典は末尾）。材料に無い数値・事実は「未確認」と書く。

## 1. 報告ヘッダ

### 対応した要件ID

実装した要件は無い。AGENT_REQUIREMENTS 第0章（版1.1、ADR-053）との関係は次のとおり。

| 項 | 内容 | 本検討との関係 |
|---|---|---|
| 0.1 金庫 | 機微情報を端末内に閉じ込める | 整合する。推論は端末内で完結し、外へ出るのはモデル重みの受信だけ。保存先は現行のバックアップ除外の仕組みに載せられる（6.6） |
| 0.2 舵 | 改善の舵は文字起こし性能。効かない機能は足さない | 緊張する。35B MoE は文字起こしにも金庫にも直接は効かない。所有者指示の例外として ADR 記録が要る（5章） |
| 0.3 執事 | 端末内エージェントを賢くする投資は 0.2 の舵より後 | 正面から当たる。本検討は「賢くする投資」そのもの（5章） |
| 0.4 実機確認 | 所有者1人に直列依存。宿題は最小に | 守る。本検討とスパイクは実機なしで閉じる範囲に限る（8章） |

### 変更ファイル

本検討書（docs/moe-streaming-study-2026-12-05.md）のみ。

### 具体的な実装内容

なし。

### 実行したテストと結果

なし（検討のみ）。

### 未確認事項・ブロッカー

- ブロッカー: 0.2 / 0.3 に対する例外の ADR が未作成。これが無いと実装に入れない。
- 主な未確認: iPhone 15（無印）での実測、iPhone 17e の仕様、Foundation Models 経路への載せ方、SpeechAnalyzer との同時使用時のメモリ、App Store 審査上の扱い。一覧は9章。

### 次の推奨作業

1. 所有者指示の例外を ADR に記録する（番号は未採番）。
2. ADR が通ったら、実機不要のスパイク（8章の S1〜S3）だけを行う。
3. 実機測定は新しい宿題にせず、既存の実機確認の束に載せられる時まで保留する。

## 2. 結論サマリ

推奨は **D（段階導入）を B（phone-store 方式）の上に載せる形**。ただし今は実装に入らず、ADR 記録と実機不要のスパイクまでに留める。

理由は2つある。主対象の iPhone 15 と同じ 6GB 級の実測があるのは B だけで（iPhone 15 Plus、メモリ 2.9GB、3.4〜6.4 tok/s。phone-store HF README）、A の Swiftlet は 8〜12GB 機が想定で iPhone 15 は想定下限未満である（Swiftlet IPHONE.md）。もう1つは第0章で、既定を現行の小モデルのまま変えず、35B を任意DLの「大物モード」に閉じ込める D なら、舵（文字起こし）と既定の体験を動かさずに済む。

B の弱みは C++ エンジン（dmeng）のブリッジと XCFramework 化が要ることだが、llama.xcframework（ADR-051）という同型の前例がある。

## 3. 方式の仕組み

### 3.1 なぜ RAM を超えるモデルが動くか

Qwen3.6-35B-A3B は MoE（Mixture of Experts）で、1トークンの計算に使うエキスパートは全体の一部だけである。そこで重みを2つに分ける。

- 常駐部: 毎トークン必ず使う密な中核（attention、DeltaNet、ルーター、共有エキスパート、埋め込み）。Swiftlet で約1.3GB@4bit（Swiftlet README）、phone-store の phone-small で 1.14GB（resident_q4。phone-store HF README）。
- ストリーミング部: ルーティングエキスパート。ストレージに置き、ルーターが選んだ分だけ読む。phone-store では 10,240 個を1エキスパート1レコードで配置し、store/ は40ファイル 18.12GB（同 README）。Swiftlet は `.qpack` 内の固定ストライド blob を `pread` 1回で取る（mmap 不使用。Swiftlet README）。

Swiftlet README によると層の75%は Gated DeltaNet（線形注意）で、KV キャッシュが伸びにくい。IPHONE.md の見積もりは KV（8K・fp16）約160MB、DeltaNet 状態約60MB。

### 3.2 キャッシュと先読み

速度を決めるのはエキスパートの読みである。Swiftlet IPHONE.md の見積もりでは、コールド時は1トークン約570MBを読み、NAND 1.5〜3GB/s から理論上限は 3〜5 tok/s になる。これを縮める手段が2つある。

- キャッシュ: 読んだエキスパートを RAM に残す。Swiftlet は 8GB キャッシュ時に 35B でヒット率 92% とするが（README）、iPhone で取れるキャッシュは 1.42GB（phone-small）〜2-3GB（Swiftlet の 8GB 機見積もり）で、この数字はそのまま当てはまらない。
- 先読み: phone-store は学習済みの小型ルーターで k 層先のエキスパートを予測し（既定 linear_k2 = 2層先）、読みを計算に重ねる。最終選択は本家のルーターが行う（phone-store HF README）。

キャッシュの方策は性能に強く効く。arXiv:2609.29032（Routide）は、512MiB LRU で需要ヒット率 0.00%、ランダム追い出しで 18.80%、576MiB LRU で 38.58% を報告し、「容量の崖」は方策とワークロードの相互作用であって必要メモリの普遍値ではないとしている。

Swiftlet のキャッシュ方策は README 本文では LRU、二次資料では LFU+recency と食い違っている。どちらが現行かは未確認。

### 3.3 exact と fast

phone-store には2つのモードがある（phone-store HF README）。

- exact: 全エキスパートの到着を待つ。生成トークンはキャッシュ状態に依存しない。
- fast: 重みの小さい未到着エキスパートを落とすことがある。iPhone の既定。iPhone 15 Plus 実測で exact との top-choice 一致は 591/600（エージェント文）。phone-small セット全体では exact 8bit 機比で prose 0.860 / agent 0.868。

数値等価性には限界がある。arXiv:2609.29032 では、完全常駐の Python 実装と電話側の生成列が5件全てで不一致だったと著者自身が書いている。

## 4. 案の比較

工数感は開発側の見立てで、根拠となる実測は無い（小・中・大の相対値）。

| | A: Swiftlet 組み込み | B: phone-store 方式の自前組み込み | C: 見送り | D: 段階導入 |
|---|---|---|---|---|
| 概要 | Swift Package `SwiftletCore` を追加し `SwiftletSession` を使う | C++ エンジン `dmeng` をブリッジし XCFramework 化 | 組み込まず、既存アプリで試すだけ | 既定は現行小モデル。35B は任意DLの「大物モード」 |
| 工数感 | 中。Swift Package で入る。OSS アプリ localLLM に組み込み実例あり | 大。llama.xcframework（ADR-051）と同型の重さ | ほぼゼロ | 土台（A か B）＋小〜中。DL・設定・排他制御の追加分 |
| 性能見込み: iPhone 15（6GB） | 実測なし。Swiftlet の想定（iPhone 16/17 Pro、8-12GB）の下限未満。動作可否から未確認 | iPhone 15 Plus（6GB）実測でメモリ 2.9GB、exact 3.4-3.7 tok/s、fast 5.8-6.4 tok/s。無印 15 の実測は無い | 該当なし | 土台に従う |
| 性能見込み: iPhone 17e | 17e の RAM 等の材料は無い。参考は iPhone 17 の約1 tok/s・RAM約2.5GB（v0.1.0 以前の測定）。17e が同等かは推測の域を出ない | 17e の実測・推定とも無い。15 Plus 実測（3.4-6.4）と 17 Pro 推定（11-14、実測ではない）の間に入るというのは推測 | 該当なし | 土台に従う |
| リスク | v0.1.0 が1件だけの若いプロジェクト。主対象機が想定外。iPhone での速度が低い | C++ ブリッジと CI ビルドの保守。アプリ側の自動DLを当方の「ユーザー起点DL」に置き換えられるか未確認。fast は exact と一致しない出力がある | 知見が開発側に残らない。所有者指示に応えない | 2系統のランタイムを抱える。大物モードの入口・排他・容量の説明が増える |
| M5 への影響 | Swiftlet 本体 Apache-2.0。`.qpack` 変換済み重みは元の Qwen の Apache-2.0 に従う（二次資料）。台帳に追加 | 再配置物 Apache-2.0（HF カード）。学習済みルーター等の派生物の扱いは要確認。台帳に追加 | なし | 土台と同じ |

出典: A は Swiftlet README / IPHONE.md、B は phone-store HF README。

### D の位置づけ

D は A・B・C と並ぶランタイムの選択肢ではなく、A か B の上に載る導入形態である。決めることは2段になる。

1. 導入形態: 入れない（C）か、既定を変えずに任意の大物モードとして入れる（D）か。既定モデルを 35B に替える形は、DL 20GB 級と 1〜6 tok/s から見て候補にしない。
2. 土台: D を選ぶ場合に A か B か。

推奨は 1 で D、2 で B。A は組み込みが軽い分スパイクの最初の対象には向くので、8章では両方を見る。

## 5. 第0章との緊張関係

本検討は 0.2 と 0.3 の両方に当たる。

- 0.2 は、文字起こしにも金庫にも効かない機能を製品化の形が決まるまで足さないと定める。35B MoE は LLM 側の強化で、文字起こし（SpeechAnalyzer / SpeechTranscriber、LLM とは別系統）の性能は上げない。金庫に対しては「賢い処理を外へ出さずに端末内でできる」という間接の効き方しかない。
- 0.3 は、端末内エージェントを賢くする投資を 0.2 の舵より後に回すと明記している。35B の組み込みはこの「後に回す」対象そのものである。

したがって本検討は、第0章の通常の優先順位の外にあり、所有者指示（X投稿 @AILogDev 2026-12-04 を受けた組み込み検討の指示）による例外である。0.2 は所有者指示の例外を ADR に記録するとしているので、次が要る。

- 検討書の作成まで: 実装を伴わないが、例外であることを ADR に残すのが筋。
- スパイク以降: ADR 無しでは着手しない。ADR には、例外の範囲（検討のみ／スパイクまで／D の実装まで）と、舵の作業を止めないことを書く。

0.4 との関係では、35B の性能は実機でしか確定しない項目が多い。所有者の宿題を増やさない制約の下では、実機が要る判断は先送りになり、開発側だけで出せる結論は「組み込める形か」までである。「実用になる速さか」は出せない。

## 6. 現行コードとの接続点と衝突点

### 6.1 モデル登録（MLXModelRegistry）

`App/PocketAgent/MLX/MLXModelRegistry.swift` L40-41 の `default` と `all` が第一の接続点になる。ただし現行の登録は MLX 形式の3種（L13-20 既定 Qwen2.5-1.5B-Instruct-4bit、L22-29 Qwen3-1.7B-4bit、L31-38 Qwen3-4B-Instruct-2507-4bit）で、`.qpack` や store/ 形式は MLX のモデルではない。同じ `all` に並べると MLXModelLoader が読もうとするので、ランタイム種別を持たせるか、PLaMo のように別の型（`PlamoModel`、`PlamoModelStore.swift` L11-24）で持つかになる。前例に合わせるなら後者。

### 6.2 DL 基盤の流用（MLXModelStore / PlamoModelStore）

規則は流用できる。ファイル取得の部分は足りない。

流用できるもの（`MLXModelStore.swift` L142-）:
- ユーザー起点DLのみ、セルラー確認、同時DLは1つ、進捗・キャンセル・削除。
- 空き容量ルール（DiskSpaceRule、必要容量の1.5倍目安）。当てはめると phone-small の DL 20.35GB で約30.5GB、Swiftlet の 18GB で約27GB の空きを求めることになる（材料の数値からの単純計算）。
- 保存先 Application Support/Models（L133-135）と、DL時の isExcludedFromBackup = true（L36-40）。

足りないもの:
- 対象 glob（L29）は *.safetensors / *.json / *.txt / *.model / *.tiktoken で、`.qpack` や store/ のファイルは拾えない。
- 完了判定。PLaMo は1ファイルのサイズ完全一致（L11-24）だが、phone-store は全ファイルのサイズと SHA-256 を manifest（moved-store.json）で照合する（phone-store HF README）。複数ファイル＋ハッシュ照合の検証が新規に要る。ModelFileValidator をそのまま使えるかは未確認。
- レジューム。Swiftlet IPHONE.md は DL がレジューム可能であるべきとする。現行の HubModelDownloader（swift-huggingface 0.13.0、HubClient(cache: nil) でファイル単位DL、ADR-052）がレジュームできるかは未確認。18〜21GB でレジューム無しは実用上厳しい。

衝突: phone-store のアプリは初回起動時に必要ファイルを自動DLする。これは現行の「ユーザー起点DLのみ」と合わない。DL は当方のストアで行い、エンジンにはローカルのパスだけを渡す形にする必要がある。dmeng がそう分離して使えるかは未確認。

### 6.3 推論経路（Foundation Models）

現行は `MLXRuntime.swift` L27-48 の MLXModelLoader がローカルディレクトリから読み、MLXLanguageModel（mlx-swift-lm 3.32.3 の MLXFoundationModels）を Foundation Models の LanguageModel として差し込む。生成は FoundationModelsTextClient 経由（日誌）と、Foundation Models セッション＋ツール（チャット、AgentRunKit 連携）の2本。

ストリーミング MoE がこの経路にそのまま載るかは未確認である。

- Swiftlet は独自の `SwiftletSession`（ストリーミングチャット、会話キャッシュ、サンプリング、キャンセル）を持つ。LanguageModel に適合させる口があるか、ツール呼び出しに対応するかは材料に無い。
- dmeng は C++ で、Swift 側のアダプタは全て自前になる。

載らない場合は、日誌の整形・要約のような「テキストを入れてテキストを得る」用途だけを別経路でつなぐことになる。チャットとエージェント（ツール呼び出し）は Foundation Models セッションに依存しているので、大物モードの対象から外すのが現実的で、7章の速度評価とも合う。

PLaMo（llama.xcframework）がアプリ内でどう呼ばれているかの詳細は材料に無く、アダプタの前例としてどこまで使えるかは未確認。

### 6.4 MLXRuntime の前提との衝突

MLXRuntime は「同時に1モデルだけ保持」「メモリ警告でアンロード（State.unloadedForMemory）」が前提である。ストリーミング MoE とは2点で衝突しうる。

- 同時保持: 現行既定（880,172,064 bytes）を載せたまま 35B の常駐部（1.14〜1.3GB）とキャッシュを持つと、6GB 機のフットプリント目標 2.96GB（phone-small）を超える方向に働く。大物モードに入る時は MLX 側をアンロードする排他制御が要る。
- メモリ警告: MLXRuntime は全部降ろす設計だが、ストリーミング MoE はキャッシュを縮めて常駐部を残す設計である（Swiftlet の「メモリ圧対応」「弾力的なキャッシュ縮小」）。警告を誰が受けてどの順で縮めるかを決める必要がある。dmeng のキャッシュは「ロックされたキャッシュ」とされ、メモリ圧でどう振る舞うかは未確認。

選択の仕組みは `Settings/ModelSettings.swift` の ModelChoice に選択肢を足す形になる。大物モードが使えない時（未DL、メモリ不足）に黙って小モデルへ落とすかどうかは、TranslationEngineChoice（ADR-050）の「不可用時は黙ってフォールバックしない」に合わせるのが一貫する。

### 6.5 SpeechAnalyzer との同時使用

文字起こし（Speech/ 配下、SpeechCapture.swift 等）は LLM とは別系統で、会議録音は UIBackgroundModes: audio で動く。35B のデコードはフォアグラウンドのみである（Swiftlet IPHONE.md）。

録音・文字起こし中に 35B を動かした時のメモリは未確認で、SpeechAnalyzer 自体のメモリ使用量も材料に無い。6GB 機で 2.9GB を使うランタイムを録音と重ねて Jetsam に落とされると、失うのは舵である文字起こしの方になる。実測が出るまでは「録音・文字起こし中は大物モードを起動しない」排他を仕様にしておくのが 0.2 に沿う。

### 6.6 20GB 級の保管場所と金庫

保管場所は現行の仕組みと整合する。Swiftlet IPHONE.md も Application Support＋バックアップ除外を前提としており、MLXModelStore の保存先（L133-135）とバックアップ除外（L36-40）にそのまま載る。モデル重みは再DL可能な公開データで機微情報ではないので、StoreFileGuard（`Persistence/Models.swift` L71-107、SwiftData ストアへの isExcludedFromBackup と FileProtectionType.completeUnlessOpen）の対象に加える必要は無い。

確認が要るのはランタイムが自分で書くファイルである。`SwiftletSession` の「会話キャッシュ」がディスクに書かれるのか、書かれるならどこかは材料に無い。会話内容を含むなら機微データで、0.1 の「金庫は機構で守る」に従い、バックアップ除外とファイル保護を当てるか、ディスクに書かせない設定が要る。dmeng についても同じ確認が要る。

容量面では、Swiftlet IPHONE.md は現実には 256GB 以上の端末が対象としている。所有者の端末の空き容量は未確認。

### 6.7 entitlement

project.yml に entitlements の記述は無く、increased-memory-limit は未使用である。

- B の phone-small はフットプリント目標 2.96GB、iPhone 15 Plus 実測 2.9GB。この測定が同 entitlement 無しのものかは材料に無く未確認。
- A は Jetsam の実用上限を 8GB 機で 5-6GB と見積もり、Pro 機では同 entitlement で引き上げ可能とする（IPHONE.md）。
- iPhone 15（6GB）のアプリ別メモリ上限と、同 entitlement が使えるか・上限がいくつかは未確認。

entitlement の要否は現時点で決められない。追加する場合は project.yml と署名設定の変更になる。

## 7. 速度の正直な評価

35B ストリーミングの現実域は、iPhone 15 級で 1〜6 tok/s である。内訳は B の iPhone 15 Plus 実測が exact 3.4-3.7、fast 5.8-6.4（phone-store HF README）、A の iPhone 17 実測が約1（Swiftlet README、v0.1.0 以前）。現行既定 1.5B は全量常駐で高速だが、数値は材料に無いので比較は定性に留める。

体感の目安として、日本語の読み上げ速度は概ね毎秒5〜8文字程度である。トークンと文字は1対1ではないが、3 tok/s は生成を待ちながら読む感じ、6 tok/s なら読む速さに追いつき、1 tok/s は短文でも待ちが支配的になる。

| 用途 | 性質 | 評価 |
|---|---|---|
| 日誌の整形・要約 | 入力が長く出力が短い。裏で待てる | 耐える。3 tok/s 以上なら実用の範囲に入りうる。1 tok/s でも短い出力なら待てる |
| 会議要約 | 同上。入力がさらに長く prefill が効く | 条件つき。デコードは耐えるが、iPhone での prefill 実測が無い（Mac の参考値は 512トークンで 70 tok/s、Swiftlet）。長い文字起こしを入れた時の待ちは未確認 |
| チャット | 対話の往復 | 耐えない。1-3 tok/s は体感的に厳しい。fast の 6 tok/s 前後でようやく読む速さに並ぶ程度で、現行小モデルの応答性には及ばない見込み |
| エージェントのツール呼び出し判断 | 短い構造化出力。複数ターン | 1回ごとは耐えるが、ターンの累積で効く。6.3 のとおり経路に載るかも未確認 |

速度以外の制約もある。持続デコードはサーマルスロットリングで速度が垂れ（Swiftlet IPHONE.md）、arXiv:2609.29032 はサーマル停止イベントを記録している。会議要約のような長い処理ほどこの影響を受ける。デコードはフォアグラウンドのみなので、「裏で待てる」は「アプリを開いたまま待てる」の意味になる。

まとめると、大物モードが向くのは日誌の整形・要約で、会議要約は prefill 次第、チャットとエージェントは対象外とするのが正直な線である。

## 8. 次にやるなら最小の一歩

前提として、ADR で例外が記録されていること。範囲は実機なしで閉じる S1〜S3 までとし、本線にはマージしない。

### 実機なしで確かめられる範囲（CI / シミュレータ / Mac）

- S1 組み込み可否（CI）: `SwiftletCore` を Swift Package として追加した枝が、現行の依存（mlx-swift-lm 3.32.3、mlx-swift 0.32.3、swift-huggingface 0.13.0、swift-transformers 1.3.5、AgentRunKit フォーク 6.1.0-pocket.1）と衝突せず iOS 27 向けにビルドできるか。並行して、dmeng を ci/build-llama-xcframework.sh と同じ型で XCFramework にできるか。どちらも結果はビルドの成否で出る。
- S2 DL 基盤の拡張（単体テスト）: 複数ファイル＋manifest の SHA-256 照合、glob の拡張、DiskSpaceRule の 20GB 級への適用を、偽の Hub を相手にテストで確かめる。実際の 20GB は落とさない。
- S3 経路の確認（コード読み、可能なら Mac 実行）: `SwiftletSession` / dmeng を LanguageModel に適合させられるか、ツール呼び出しの口があるか、会話キャッシュがどこに書かれるかを、ソースを読んで確定する。Mac で実際に動かせば prefill と出力の質も見られるが、18GB の DL を CI の macOS ランナーで行えるかは未確認で、できなければコード読みまでとする。

シミュレータで Metal の推論が意味のある形で動くかは未確認なので、シミュレータに頼る確認は S1 のビルドとリンクまでに留める。

### 実機が要る範囲（今回はやらない）

- iPhone 15（無印）でのメモリフットプリントと Jetsam 上限、entitlement の要否。
- デコード速度と prefill 速度、サーマルによる低下。
- SpeechAnalyzer と同時使用した時のメモリ競合。
- 20GB 級 DL の実際の所要時間とレジュームの挙動。

これらは新しい宿題として所有者に渡さない。S1〜S3 の結果で D の実装に進むと決まった時に、既存の実機確認の束へ1回分としてまとめる。

## 9. 未確認事項の一覧

端末・性能
- iPhone 15（無印）での動作と実測（A・B とも。B の実測は iPhone 15 Plus）。
- iPhone 17e の RAM・ストレージ等の仕様と、そこでの性能（材料なし）。
- iPhone 17 Pro の 11-14 tok/s は推定で、実測ではない。
- iPhone での prefill 速度。
- Swiftlet v0.1.0 以降の iPhone 実測（約1 tok/s は v0.1.0 以前の測定）。
- Swiftlet のキャッシュ方策（LRU か LFU+recency か）。

メモリ・OS
- iPhone 15（6GB）のアプリ別メモリ上限（Jetsam）。
- increased-memory-limit entitlement が iPhone 15 で使えるか、上限はいくつか。
- phone-store の iPhone 15 Plus 実測が同 entitlement 無しの値か。
- SpeechAnalyzer のメモリ使用量と、35B と同時使用した時の挙動。
- dmeng の「ロックされたキャッシュ」がメモリ警告でどう振る舞うか。

組み込み
- `SwiftletSession` / dmeng を Foundation Models の LanguageModel に適合させられるか。ツール呼び出しへの対応。
- `SwiftletCore` と現行依存の共存可否。
- dmeng を、アプリ側の自動DLと切り離してローカルパスだけで使えるか。
- HubModelDownloader がレジュームに対応するか。ModelFileValidator を複数ファイル＋SHA-256 照合に使えるか。
- ランタイムが書くファイル（会話キャッシュ等）の場所と内容。
- PLaMo（llama.xcframework）のアプリ内での呼び出し構造が、アダプタの前例としてどこまで使えるか。
- シミュレータで Metal 推論が動くか。CI の macOS ランナーで 18GB の DL ができるか。

審査・権利
- インストール後に 18-21GB を DL する設計の App Store 審査上の扱い。ガイドライン 2.5.2 との関係は「モデル重みはコードではない」という解釈が一般的だが最終判断は Apple で、確証は無い。Swiftlet 著者の「確立した慣行」は著者見解。
- prefetchable-store の学習済みルーター等、派生物のライセンス上の扱い（M5 で要確認）。
- `.qpack` 変換済み重みの配布条件（元の Qwen の Apache-2.0 に従うというのは二次資料）。

その他
- 所有者の端末の空き容量。
- 工数（本書の小・中・大は見立てで、根拠となる実測は無い）。

## 出典

- Swiftlet: github.com/leonickson1/Swiftlet（README、IPHONE.md、2026-12-05 閲覧）
- phone-store: huggingface.co/jalenluorion/phone-store-qwen36-35b-a3b README（実リポジトリ名 Qwen3.6-35B-A3B-prefetchable-store、2026-12-05 閲覧）
- arXiv:2609.29032「Paging the Experts: A Reproducible Characterization of Flash-Backed MoE Inference on iPhone」（2026-09-24 投稿）
- ポケット執事側の記述（AGENT_REQUIREMENTS 第0章、ファイル:行、ADR 番号）は検討時に実読したリポジトリの現行コードによる。
