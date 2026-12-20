# 大物モードのエンジン方式 比較検討書（dmeng と Corvelis）

- 日付: 2026-12-07
- 対象: ポケット執事（iOS、beesan82/pocket-agent-ios）の大物モード（ADR-054 / ADR-055、D × B）
- 種別: 検討のみ（実装なし、ADR なし）。推奨を所有者が採択したら ADR-056 として記録する。
- 根拠: 当方の文書・コードと、Corvelis/Qwen4-iPhone の clone（`/tmp/qwen4-iphone`、HEAD b7f0511）の実読。材料に無い数値・事実は「未確認」と書く。
- 経緯: 2026-12-06 に X 投稿者 @AILogDev が別方式の実装（Corvelis/Qwen4-iPhone）を公開し、所有者が 2026-12-07 に「段階 2 に入る前に Corvelis 方式と比較検討する」と決めた。本書がその比較である。

## 1. 報告ヘッダ

### 対応した要件ID

実装した要件は無い。関係する要件は次のとおり。

| 項 | 本検討との関係 |
|---|---|
| 0.1 金庫 | どちらの方式も推論は端末内で、通信はモデルの取得だけ。Corvelis では、同梱バイナリが同リポジトリのソースから作られたことを当方が確かめていない点が残る（5.4、5.6） |
| 0.2 / 0.3 | ADR-054 / ADR-055 の例外の範囲内の検討。ただし Corvelis へ切り替えるとモデルが Qwen3.6 から Qwen4 に替わり、例外の対象そのものが変わる（3.2） |
| 0.4 実機確認 | 推奨の条件に実機での確認を入れない。実機確認は段階 6 の 1 回に束ねる既定を守る |
| FR-14 / FR-15 | 端末内モデルのロード・解放とモデル資産管理（ADR-055 の影響要件）。切り替える場合は DL のカタログと容量が変わる（5.3） |

### 変更ファイル

本書（`docs/moe-engine-comparison-2026-12-07.md`）のみ。

### 具体的な実装内容

なし。

### 実行したテストと結果

なし（文書のみ。`docs/**` の変更では CI は走らない）。

この作業環境では次の操作に許可が下りず、実行できなかった。該当する事実は依頼文の記録に頼っており、本文ではそのつど出典を書いた。

- Corvelis の clone での `git log` と `git show 63c5e01`（コミット数、作成日、メモリゲート撤廃コミットの差分）。ゲートが現在のツリーに無いことは `QwenRuntime.mm` の実読で確かめた。
- PR #26 の枝の取得（`DmengBigModeEngineTests.swift` はこの worktree の main に無く、中身を読めていない）。3b のテストについては計画書の段階 3b と依頼文の要約に基づいて書いた。

### 未確認事項・ブロッカー

- ブロッカー: 無い。推奨（dmeng 維持）なら、段階 2 の所有者作業（`ios-ci.yml` の Web UI 適用）がこれまでどおり唯一の関門になる。
- 主な未確認: iPhone 15（無印）での動作と速度（両方式とも実測なし）、Corvelis の 6GB 機での動作、Corvelis の同梱バイナリとソースの一致、Qwen4-35B-A3B と Qwen3.6-35B-A3B の日本語要約の質の差。一覧は 10 章。

### 次の推奨作業

1. 所有者が本書の推奨（dmeng 維持）を採るか決め、ADR-056 に記録する。
2. 採るなら、計画どおり段階 2 の Task 2-1（dmeng のピンと CMake の成果物の形の確定）に進む。
3. 7 章の再検討の条件は、段階 2 の作業中に観測する（実機は使わない）。

## 2. 結論

推奨は **dmeng 維持**。段階 2（dmeng の XCFramework 化と、所有者による `ios-ci.yml` の Web UI 適用）にこのまま進む。

決め手は 3 点である。

1. **主対象機（6GB）での証拠の差。** dmeng には 6GB 機（iPhone 15 Plus）の実測がある。Corvelis は 12GB 機（iPhone 17 Pro）でしか確かめられておらず、著者自身が初版で 12GB 機を要求するゲートを入れていた。ゲートを外した後に 6GB 機で確かめた記録は無い。この差は実機でしか埋まらず、埋めようとすると所有者の宿題が増える（0.4）。
2. **切り替えはエンジンだけでなくモデルの交換になる。** Corvelis のエンジンは GGUF のアーキテクチャ `qwen4exp`（Qwen4-35B-A3B）だけを受け付け、それ以外は読み込み時に弾く。ADR-055 の対象である Qwen3.6-35B-A3B は動かせない。加えて、マージ済みの段階 3a の抽象（トークン単位）が使えなくなり、DL は 20.35GB から 29.8GB に増え、単体で 18.3GB のファイルをファイル内レジューム無しで落とすことになる。
3. **所有者関門の重さは限られている。** 段階 2 の所有者作業は、作業枝に 11 行を貼って `timeout-minutes` を 1 か所直す 1 回きりで、失敗しても壊れるのは作業枝だけである（設計書 2 章）。Corvelis で関門が消えるのは第三者のバイナリ（51MB）をそのまま使う場合だけで、自前で作り直すなら CI のステップ追加（所有者作業）が戻ってくる。

「6GB 機での証拠」と「段階 2 の所有者関門が消えること」は反対向きに効く一番大きな材料同士で、本書は前者に重みを置いた。後者は 1 回で終わる既知の手間だが、前者は大物モードが主対象機でそもそも動くかを左右し、しかも開発側だけでは確かめようがないからである。

## 3. 比べる 2 方式

### 3.1 要点

| | dmeng（現行計画） | Corvelis（候補） |
|---|---|---|
| モデル | Qwen3.6-35B-A3B（`jalenluorion/Qwen3.6-35B-A3B-prefetchable-store` の phone-small） | Qwen4-35B-A3B（`unsloth/Qwen4-35B-A3B-GGUF` ほか） |
| 重みの形式 | 専用ストア（moved-store）。49 parts | GGUF（2 分割） |
| エンジン | dmeng（C / C++ / Objective-C++） | llama.cpp のフォーク（PrismML-Eng/llama.cpp を土台に、tc-mb/llama.cpp-omni のエキスパート読み出しと Qwen4 対応を取り込んだもの。`third_party/llama.cpp/UPSTREAM.md`） |
| 取り込み方 | CMake から XCFramework を自前で作る（新規スクリプト） | Swift パッケージ `PocketQwen` を依存に足す。ネイティブ部は同梱の `PocketQwenNative.xcframework` |
| 公開 API | トークン単位（prefill / step / stepSample / sync） | メッセージ単位（`QwenSession.prepare` / `generate` / `release`） |
| 6GB 機の実測 | iPhone 15 Plus で footprint 2.9GB、exact 3.4–3.7 tok/s、fast 5.8–6.4 tok/s | 無い |

### 3.2 実読で見つかった、依頼文の前提との食い違い

**モデルが違う。** 依頼文は Corvelis の重みについて「元の Qwen3.6-35B-A3B は Apache-2.0（検討書の記録）」と書くが、実読の結果、Corvelis が動かすのは Qwen4-35B-A3B である。

- `QwenRuntime.mm` の `loadModel` は、GGUF の `general.architecture` が `qwen4exp` でなければ "These files are not the supported Qwen4 GGUF." で弾く（488–491 行）。
- カタログ（`lib/data/model_store.dart`）の取得元は `unsloth/Qwen4-35B-A3B-GGUF` と `mattyatea/Qwen4-35B-A3B-UD-IQ4_XS-JA-NoZhLeak-GGUF` である。
- `NOTICE` は "Qwen4-35B-A3B is by the Alibaba Qwen Team. The app downloads the Apache-2.0 GGUF distribution ... from Unsloth." と書き、README は元の重みのライセンスとして `Qwen/Qwen4-35B-A3B` の LICENSE へリンクしている。
- フォークには Qwen3.5 系の `qwen35moe` の計算グラフもあるが、スロット窓（`moe_gguf_decode_window`）が効くのは `LLM_ARCH_QWEN4EXP` のときだけで（`llama-model.cpp` 1595 行）、ランタイムも `qwen4exp` 以外を弾く。出荷されたバイナリで Qwen3.6 を動かす道は無い。

したがって Corvelis への切り替えは「同じモデルを別のエンジンで動かす」ではなく、「モデルとエンジンを同時に替える」ことになる。Qwen4 と Qwen3.6 で日本語の要約の質がどう違うかは、材料が無く未確認である。ADR-054 / ADR-055 は Qwen3.6-35B-A3B を名指しした例外なので、切り替えるなら例外の対象を Qwen4 に替えることも所有者の判断に含まれる。

**先読みと park は、出荷構成では使われていないように読める。** 依頼文の指示どおり、断定はせず未確認とする。読んだ範囲の根拠は次のとおり。

- 先読み（lookahead prefetch）は、環境変数 `LLAMA_MOE_LOOKAHEAD_PREFETCH` が無ければ off になる（`llama-moe-slot.cpp` 191–209 行）。`QwenRuntime.mm` も Swift ラッパも環境変数を設定せず、`llama_set_moe_lookahead_prefetch_depth` も呼ばない。Qwen4 の計算グラフ（`src/models/qwen4exp.cpp`）には lookahead の参照が無い（参照しているのは `qwen35moe.cpp`）。
- 生成後にエキスパートの物理ページを捨てる park（`llama_moe_park_expert_memory`）と静的 prewarm（`llama_moe_prewarm_experts`）は公開 API としてあるが、`QwenRuntime.mm` からは呼ばれていない。
- 実機で動かして確かめてはいない。llama-moe-slot.cpp（3,015 行）は全部は読んでおらず、内部で自動的に呼ぶ経路を見落としている可能性は残る。

## 4. 比較表

| 軸 | dmeng（現行計画） | Corvelis | 有利な側 |
|---|---|---|---|
| 1. 6GB 機で動く見込み | iPhone 15 Plus（6GB）の実測あり（2.9GB、entitlement あり）。無印 15 の実測は無い | 確認機は iPhone 17 Pro（12GB）のみ。初版は 12GB 機を要求するゲートつき。撤廃後の 6GB 機の記録は無い。無印 15 も Plus も実測なし | dmeng |
| 2. エキスパートの読み | 専用ストア＋学習済みルーター（linear_k2）で 2 層先を先読み。exact / fast | GGUF を mmap＋層ごとのスロット窓（LRU）。先読みの仕組みはあるが出荷構成で有効かは未確認（3.2） | 形式と先読みの作りが違う。どちらも全重みを RAM に載せない |
| 3. DL 容量と段階 1 | 20,352,447,020 バイト。必要な空き 30,528,670,530 バイト。最大の単体ファイル 1,135,001,600 バイト。段階 1 は実装済み | 最小構成 29,809,193,248 バイト。当方の規則で必要な空き 44,713,789,872 バイト。最大の単体ファイル 18,288,935,008 バイト。取得器と定数は作り直し | dmeng |
| 4. 組み込みと供給網 | 新規スクリプト＋所有者の Web UI 作業 1 回＋キャッシュ運用。ソースはピン留めした上流から毎回ビルド | `project.yml` と `Package.resolved` だけで入り、所有者関門が消える。代わりに第三者のバイナリ（51MB）を未検証のまま取り込む。著者 1 人の公開直後のリポジトリ | 手間は Corvelis、確かさは dmeng |
| 5. 3a / 3b の資産 | そのまま使う。3b の RED テスト（PR #26）も使う | 3a の抽象はトークン単位で実装できず作り替え。PR #26 は 1 本も流用できない | dmeng |
| 6. ライセンスと M5 | エンジン MIT、Swift ラッパ MIT、重み Apache-2.0 | 本体 Apache-2.0、llama.cpp / ggml MIT、同梱部品のライセンスはフレームワーク内。重みは Unsloth の GGUF（NOTICE は Apache-2.0 と書く）。台帳の項目が増え、バイナリとソースの一致という確認項目が加わる | 危険度の差は大きくない。確認の手間は dmeng が少ない |
| 7. 速度の見込み | 6GB 級の実測 3.4–6.4 tok/s | 公表値なし | dmeng（材料がある側） |

## 5. 軸ごとの検討

### 5.1 6GB 機（iPhone 15 無印）で動く見込み

dmeng には主対象と同じ 6GB 級の実測がある。phone-store の README によると、iPhone 15 Plus でメモリ 2.9GB、exact 3.4–3.7 tok/s、fast 5.8–6.4 tok/s で、スパイク S3 のとおり increased-memory-limit entitlement ありのアプリでの値である。iPhone 15 無印と 15 Plus はどちらも 6GB だが、無印の実測は無い。同じ 6GB で同じ entitlement が使えるなら近い結果になると見込めるものの、無印で同 entitlement が使えるか、上限がいくつかは未確認のままである（検討書 9 章から変わらない）。

Corvelis には 6GB 機の材料が無い。

- README の動作確認機は iPhone 17 Pro だけで、デモも同機での収録である。
- 依頼文の記録によると、初版は読み込み時に「物理メモリ 11GiB 以上、アプリが使えるメモリ 5GiB 以上」を要求し、弾くときの文言は "Qwen4 needs a 12 GB iPhone" だった。同日（2026-12-06 16:44）のコミット 63c5e01 でゲートが外され、README の該当記述も消えた。本書の環境では `git show` を実行できず、差分そのものは読めていない。現在の `loadModel`（`QwenRuntime.mm` 425–498 行）にメモリ量のゲートが無いことは実読で確かめた。弾くのはシミュレータと Metal の初期化失敗だけである。
- ゲート撤廃に合わせて 6GB 機で確かめたという記録は、README、CHANGELOG、コード内のどこにも無い（コミットメッセージは依頼文の記録による）。

コードの作りも 12GB 級を前提にしているように読める。`loadModel` は `os_proc_available_memory()` を見て、層ごとのスロット窓を 16 / 20 / 24 / 32、バッチの上限を 32〜512 に切り替える（450–458 行）。当方が使うテキストだけの要求ではバッチ要求が 128 になる（`open` 544–545 行）ので、その場合の分岐は次のとおり。

| アプリが使えるメモリ | スロット窓 | バッチ上限 |
|---|---|---|
| 7GiB 以上 | 32 | 512 |
| 5.75GiB 以上 | 24 | 512 |
| 5.5GiB 以上 | 20 | 256 |
| 5.375GiB 以上 | 16 | 128 |
| 5.25GiB 以上 | 16 | 64 |
| それ未満 | 16 | 32 |

64K を超えるコンテキスト（Q8 の KV キャッシュ）ではメモリ量によらず窓は 16 になる。どの分岐の閾値も 5.25GiB 以上で、物理メモリ 6GB の機種でアプリが使える量がそこに届くとは考えにくい（推測）。iPhone 15 では最小の分岐（窓 16、バッチ上限 32）で動くことになるはずで、その構成で動かした記録は無い。窓 16 のときに常駐する量（密な部分の GPU バッファ＋各層 16 スロット分のエキスパート）が何 GB になるかも、材料が無く未確認である。

もう 1 つの違いは、メモリが足りないときの落ち方である。Corvelis はコンテキストの確保に失敗するとバッチを 64、32 と縮めて再試行し、それでも駄目なら `QwenErrorMemory` を返す（500–529 行）。ただしこれは確保の失敗を拾う仕組みで、確保に成功した後に Jetsam に落とされる場合は拾えない。mmap した読み取り専用ページがアプリのフットプリントにどう数えられるかも未確認である。

まとめると、dmeng は「6GB 級で動いた実測がある、無印は未確認」、Corvelis は「6GB 級で動くかどうか自体が未確認、著者自身は初版で 12GB を要求していた」で、証拠の段階が違う。

### 5.2 エキスパートのフラッシュ読みの仕組み

どちらも MoE の性質（1 トークンで使うエキスパートは一部）を使い、全重みを RAM に載せない設計である。違いは重みの形式と先読みの作りにある。

dmeng は重みを専用のストア形式に並べ直す。常駐部（resident_q4、1,135,001,600 バイト）を RAM に置き、ルーティングエキスパートは `store/layer_00.bin`〜`layer_39.bin`（各 452,984,832 バイト）から読む。学習済みの小型ルーター（linear_k2）で 2 層先のエキスパートを予測して読みを計算に重ね、最終の選択は本家のルーターが行う。exact は全エキスパートの到着を待ち、fast は重みの小さい未到着エキスパートを落とすことがある。キャッシュ量は C API の `dm_set_cache_bytes` で変えられる。

Corvelis は配布されている GGUF をそのまま mmap で開く（`load_mode = LLAMA_LOAD_MODE_MMAP`）。全層を GPU に載せる設定（`n_gpu_layers = 999`）で、密な部分は GPU バッファに常駐する。ルーティングエキスパートは、`moe_gguf_decode_window`（`llama.h` のコメント: "read routed experts from the original GGUF into this many slots per layer"）で決まる層ごとのスロットに読み込み、LRU で入れ替える（`llama-moe-slot.h`）。先読み、静的 prewarm、生成後の park の仕組みはあるが、3.2 のとおり出荷構成で使われているかは未確認である。読んだ範囲では、dmeng の fast のように未到着のエキスパートを落とす仕組みは見当たらず、ミスしたエキスパートは計算の途中で待って読む（`llama-moe-slot.cpp` 123–125 行のコメント "misses still install on the critical path"）。

形式の違いは DL にも効く。dmeng は専用ストアの分だけ小さく（5.3）、Corvelis は一般の GGUF なので量子化の種類を選べる（UD-IQ3_S、UD-Q4_K_M、日本語調整版の JA-NoZhLeak）。

### 5.3 DL 容量と段階 1 の流用可否

最小構成どうしで比べると、dmeng の phone-small は 20,352,447,020 バイト、Corvelis の UD-IQ3_S は 18,288,935,008 ＋ 11,520,258,240 ＝ 29,809,193,248 バイトで、差は 9,456,746,228 バイトである。ほかの構成は UD-Q4_K_M が 35,184,587,040 バイト、JA-NoZhLeak が 20,516,282,464 ＋ 11,520,258,240 ＝ 32,036,540,704 バイトになる。画像用の mmproj（899,283,200 バイト）は当方では使わないので数えない。

当方の空き容量の規則（`DiskSpaceRule`、本体の 1.5 倍）に当てると、必要な空きは次のようになる。

- dmeng（phone-small）: 30,528,670,530 バイト（約 30.5GB）
- Corvelis（UD-IQ3_S）: 29,809,193,248 × 1.5 ＝ 44,713,789,872 バイト（約 44.7GB）

1.5 倍の余裕の一部は、dmeng がモデルディレクトリに作る派生データ（`.dmeng/`）のためでもある（設計書 3 章。大きさは未確認）。llama 側はモデルの横に派生ファイルを書かず、プロンプトの途中状態（prefix）もメモリ内に持つだけである（`QwenRuntime.mm` の `Prefix` と `savePrefix`）。そのため Corvelis に切り替えるなら、倍率を 1.5 倍のまま使うか、Corvelis 自身の規則（ファイルの合計＋予備 1,000,000,000 バイト。`model_store.dart` の `reserveBytes`）に近づけるかを決め直すことになる。後者なら 30,809,193,248 バイトで、README の「30.81 GB」と一致する。

DL で見落とせないのはファイル内のレジュームである。当方の `HubBigModelDownloader` は `HubClient(cache: nil)` を使っており、ファイル内の途中再開が効かない（設計書 3 章「段階 1 で確定した値」）。dmeng なら取り直しの最悪は最大の単体ファイルの 1,135,001,600 バイトで済む。Corvelis の第 1 シャードは単体で 18,288,935,008 バイトあり、終わり際に失敗すると約 18.3GB を取り直すことになる。Corvelis のサンプルアプリは Range で再開する（`.part` に追記し、`Content-Range` を照合する）が、これは Flutter 側の Dart のコードで、当方では使えない。切り替えるなら、Range による再開を当方の取得器に新しく書くかどうかの判断が要る。

段階 1 の資産のうち、流用できるのは次のものである。

- `BigModelStore` の状態機械（`notDownloaded` / `downloading` / `verifying` / `downloaded` / `failed`、`busy`、キャンセル、DL 中の削除、`ModelDownloadGate` による MLX・PLaMo との排他、バックアップ除外、シミュレータでの拒否）。
- `ManifestModelVerifier.verify(directory:entries:)`。`ManifestFileEntry` の配列を渡せば、固定の 2 ファイルにも使える。

作り直しになるのは次のものである。

- 取得器。今はマニフェスト（`moved-store.json`）を最初に取り、`phone-small` プロファイルの 49 件を落とす。Corvelis 方式ではマニフェストが無く、ファイル名・サイズ・SHA-256 を当方のコードに固定する形になる（Corvelis のカタログと同じ形）。照合済みの印も、今はマニフェストの SHA-256 を書いているので、中身を決め直す。
- `BigModel` の定数（リポジトリ ID、revision、合計バイト数、表示名、ライセンス）。`profileName` は不要になる。
- `BigModelStoreTests` のうち取得器に寄った部分（マニフェストの取得失敗、マニフェストどおりのサイズで再開、印とマニフェストの一致を見る `refresh`、`.dmeng/` ごと消える削除）と、`MovedStoreManifestTests`。

### 5.4 組み込み工数と供給網のリスク

dmeng は、上流の `Package.swift` が `unsafeFlags` を含むためリモート依存にできない（スパイク S1）。CMake から XCFramework を作るスクリプト（`ci/build-dmeng-xcframework.sh`）を新しく書き、`ios-ci.yml` にキャッシュ復元とビルドの 2 ステップを足し（所有者の Web UI 作業）、Codemagic のキャッシュを設定する。Metal 構成（`DM_METAL`、`src/core/gpu_gemm.mm`）を CMake で再現できるか、初回ビルドが 90 分に収まるかは未確認で、再現できなければ (b) ソースのベンダーへ退く（設計書 1 章）。代わりに、ソースはピン留めした上流から毎回自分たちでビルドするので、取り込むバイナリの出自を疑う必要は無い。

Corvelis は `Package.swift` が `binaryTarget(path: "Frameworks/PocketQwenNative.xcframework")` と Swift ターゲットだけで、`unsafeFlags` を含まない（swift-tools 6.0、iOS 18 以上）。`project.yml` にパッケージを足して `App/Package.resolved` にピンを書けば入る見込みで、`ios-ci.yml` の変更が要らないので段階 2 の所有者関門は消える。当方の CI でそのまま通るか（XcodeGen での動的フレームワークの埋め込み、strict concurrency、版ずれ検査）は、S1 と同じく CI で確かめるまで未確認である。

その代わりに、次の供給網の話を引き受けることになる。

- 取り込むのは第三者が作ったバイナリである。XCFramework は 51MB で、device スライスの中身は本体 9,724,416 バイトと Metal ライブラリ 2 つ（`default.metallib` 16,263,716 バイト、`default-tensor.metallib` 16,716,276 バイト）。
- 同梱バイナリが同じリポジトリのソースから作られたことを、当方は確かめていない（再ビルドして比べていない）。Corvelis の CI（`.github/workflows/checks.yml`）も、コミット済みのバイナリでパッケージをビルド・テストするだけで、バイナリを作り直して比べる工程は無い。
- 確かめるには `scripts/build_swift_framework.py` で作り直すことになる。このスクリプトは podspec のソース一覧から clang で直接ビルドし、Metal ライブラリを作って XCFramework にまとめる。macOS、Python 3、CocoaPods（`pod ipc spec` を使う）、Metal Shading Language 4.0 に対応した Metal Toolchain が要る。当方には Mac が無いので、作り直すなら CI で行うことになり、結局 `ios-ci.yml` へのステップ追加（所有者作業）が戻ってくる。当方の CI ランナー（xcode-27）に CocoaPods と Metal Toolchain があるかは未確認である。ビルドが再現可能（同じソースから同じバイト列が出る）かも未確認で、再現しなければ比べても一致の確認にはならない。
- リポジトリは著者（Corvelis）1 人で、依頼文の記録では 2026-12-06 作成、7 コミット、スター 1 である。著者自身が「9 割ネタで作ってます」と書いている（依頼文の記録。リポジトリ内には無い）。コードは個人プロジェクト「StackChan Pet Talk」の iOS ランタイムからの転用である（`QwenRuntime.mm` 冒頭と `NOTICE`）。
- ネイティブのソース（`packages/qwen_runtime/ios/Classes/` と、llama.cpp フォークのベンダー `third_party/` 約 18MB）とビルドスクリプトは全部同じリポジトリにあるので、自前でホストし自前でビルドする形へ移る道はある。

金庫の観点では、設計書 1 章はビルドのたびに上流ソースを grep して通信 API が無いことを確かめる方針にしている。Corvelis のソースを grep すると、通信 API（NSURLSession、curl、socket、getaddrinfo）の出現は `common/http.h` だけで、これは podspec のソース一覧に入っていない。podspec は `resolv` と `Security` をリンクしているが、それを使う呼び出しは見つからなかった。ただしこれはソースの話で、同梱バイナリについては上の一致の確認ができるまで同じことは言えない。

### 5.5 3a / 3b の既存資産への影響

段階 3a（PR #25、マージ済み）は、トークン単位の `BigModeEngine` プロトコル（`prefill` / `nextToken(sampling:)` / `setCacheMode` / `release`）と、swift-transformers の Tokenizers によるプロンプト構築（`TokenizerBigModePrompt`）の上に作ってある。`PocketQwen` はメッセージ単位の API で、チャットテンプレートの適用（llama.cpp の `common_chat_templates`、Jinja、`enable_thinking` を渡す）とトークナイズがネイティブの内側にある。トークン単位の口も、キャッシュ量の制御も、終了トークンの指定も無いので、`BigModeEngine` を `PocketQwen` の上に実装することはできない。

切り替える場合に要る作り替えは次のとおり。

- テキスト層の抽象を、メッセージ単位（メッセージと設定を渡し、テキストの断片を受け取る）に替える。`BigModeTextClient` は `QwenSession` への薄いアダプタになる。`ChatMessage` の `.system` / `.user` / `.assistant` を `QwenMessage` に写し、`extraFields` の `max_tokens`（512）と `temperature`（0.7）、`top_p`（0.8）、`repetition_penalty`（1.1）を `QwenOptions` に写し、`thinking` は false にする。`top_k` と `min_p` は当方が渡していないので、`QwenOptions` の既定（40 と 0.05）が使われる。コンテキスト長（既定 2,048）は日誌の本文の長さから決め直す。
- `onToken` は呼び出し元のキュー外（バックグラウンドキュー）で断片を渡すので、それを `.content` の差分として流す。取り消しは `QwenSession` が呼び出し元のタスクの取り消しを見て 1 トークンごとに止め、`CancellationError` を返す。途中までの断片は `onToken` で既に流れているので、「途中まで書けた要約を残す」は保てる。
- `TokenizerBigModePrompt` は要らなくなる。`ThinkingFilter` は残しても害は無い（Corvelis は thinking を切ると、テンプレートが `<think>` で終わる場合に `\n</think>\n\n` を足して閉じる。`formatPrompt` 417–421 行）。
- `BigModeRuntime` のメモリ警告の 1 回目（`setCacheMode(.reduced)`）に対応する操作が無い。キャッシュを縮める段が無くなり、メモリ警告時は解放だけになる。`QwenSession.release()` はキューに積まれた仕事が終わるのを待つので、生成中に解放するときは先にタスクを取り消す順序にする。
- 3a のテストの一部を書き直す。`BigModeTextClientTests`（8 本）のうち、偽のエンジンにトークンを流させる前提のもの（終了トークンで止まる、`maxTokens` で止まる、取り消し後に 1 トークン生成が呼ばれない、thinking のタグ）は書き直しになる。ツールを渡すとエラー、本文をログに書かない、は形を変えて残せる。`BigModeRuntimeTests`（7 本）は、メモリ警告 1 回目でキャッシュ設定が呼ばれるテストが変わり、ほかは残せる見込みである。

段階 3b の RED テスト（`DmengBigModeEngineTests`、PR #26）は、dmeng の形（`open(directory:)`、moved-store の配置、`.dmeng/` を作らないこと）に全面的に依存している（依頼文の要約と計画書 3b による。本書の環境では中身を読めていない）。1 本も流用できないので、PR #26 は閉じて、Corvelis 用の新しいテスト（ファイルが無いときのエラー、`qwen4exp` でない GGUF を弾くこと、シミュレータで弾くこと、既定のディレクトリがストアの保存先と一致すること）に替えることになる。

段階 4・5 は、容量の表示の数値と、モデル名・ライセンス名の表示、行き先の配線が変わる程度である。段階 6（entitlement と実機確認）はどちらの方式でも同じで、Corvelis のサンプルアプリも当方と同じ `com.apple.developer.kernel.increased-memory-limit` を使っている（`ios/Runner/Runner.entitlements`）。

### 5.6 ライセンスと M5 への影響

Corvelis 本体とアプリ側のコード（Swift・Flutter のインターフェース）は Apache-2.0、ベンダーした llama.cpp / ggml は MIT である（README、`NOTICE`）。同梱の第三者部品（nlohmann JSON、miniaudio、stb、xxhash、sha 系、subprocess ほか）のライセンスファイルは `assets/licenses/` にあり、ビルドスクリプトがフレームワーク内の `Licenses/` に `NOTICE` と一緒にコピーする（`build_swift_framework.py` 123–124 行）。重みは Unsloth が配る GGUF で、`NOTICE` は Apache-2.0 の配布物と書く。元の Qwen4-35B-A3B のライセンス文は読んでいない（README が Qwen Team のリポジトリの LICENSE へリンクしている）。3.2 のとおり、依頼文にある「元の Qwen3.6-35B-A3B は Apache-2.0」は、Corvelis のモデルには当てはまらない。

切り替える場合に M5 の台帳へ足す項目は次のとおり。

- Corvelis/Qwen4-iPhone（Apache-2.0）。ピンにするコミット。
- llama.cpp フォーク（MIT）と、その取り込み元（PrismML-Eng/llama.cpp `5d80cff0`、tc-mb/llama.cpp-omni `96bbf617`、ggml-org/llama.cpp の Qwen4 対応。`UPSTREAM.md`）。
- 同梱の第三者部品（上記）。
- 重み: `unsloth/Qwen4-35B-A3B-GGUF`（revision `93903a4ac761af2b3f55e5f42e42a5264031f542`）と、元の Qwen4-35B-A3B。日本語調整版を使うなら `mattyatea/Qwen4-35B-A3B-UD-IQ4_XS-JA-NoZhLeak-GGUF`（revision `41c8c627a8215dc82600103de4f18da85cce194e`）。
- 転用元の StackChan Pet Talk（著作権表示 "StackChan Pet Talk contributors"）。

dmeng 側（MIT ＋ Apache-2.0）と比べて、ライセンスの危険度に大きな差は無い。ただし Corvelis には「同梱バイナリとソースが一致するか」という固有の確認項目が増える。ライセンス表示はソースの側にあり、バイナリがそのソースから作られたことが確かめられて初めて、表示が中身と合っていると言える。

### 5.7 速度の見込み

dmeng には 6GB 級の実測がある。iPhone 15 Plus で exact 3.4–3.7 tok/s、fast 5.8–6.4 tok/s（phone-store の README）。

Corvelis は速度の数値（tok/s）をリポジトリのどこにも書いていない。デモ動画（iPhone 17 Pro）はあるが、そこから数値は読み取らない。仕組みから言えるのは次のことまでである。

- 律速はエキスパートの読みで、これは dmeng と同種である。Corvelis のコード自身も「デコード時間は読んだバイト数の合計に沿う」と書いている（`llama-moe-slot.cpp` 46–50 行のコメント。著者の測定の記述で、機種は書かれていない）。
- 6GB 機では 5.1 のとおりスロット窓が最小の 16 になるはずで、窓が狭いほどミスが増えて読みが増える方向に働く（推測）。先読みが出荷構成で off なら（3.2）、読みを計算に重ねる効果も無い。
- どれだけ遅くなるかの数値は無い。作らない。

日誌の要約で要る速さの線は、検討書 7 章の線を使う。日誌の要約は 1 回の生成で、出力の上限は `max_tokens` 512 である。デコードだけで見ると、上限まで出したときの時間は 512 ÷ 3.4 ≒ 151 秒、512 ÷ 6.4 ＝ 80 秒になる（dmeng の実測からの計算）。検討書は 3 tok/s 以上なら実用の範囲に入りうる、1 tok/s でも短い出力なら待てる、としている。1 tok/s で上限まで出すと 512 秒（約 8.5 分）で、アプリを前面に出したまま待つには長い。prefill の時間は両方式とも iPhone での実測が無い。Corvelis は `QwenResponse` に prefill 秒数とデコードの tok/s を返すので、採るなら測るのは容易だが、測ること自体は実機の作業になる。

## 6. 推奨の根拠と重みづけ

2 章の決め手を、反対向きの材料と並べて書く。

Corvelis に有利な材料のうち一番大きいのは、段階 2 の所有者関門が消えることである。設計書 2 章の手順では、所有者に作業枝へ差分を貼ってもらうまで dmeng の XCFramework は CI で一度も作られない。所有者の手が空くまで段階 2 と 3b が止まる。

それでも dmeng を採るのは、次の理由による。

- 所有者関門は 1 回で終わり、中身（11 行の追加と 1 行の書き換え）も、失敗したときに壊れる範囲（作業枝だけ）も分かっている。待つ間も段階 1・3a は進められてきたし、段階 4 の Core 側も進められる。
- 6GB 機での証拠の差は、開発側の作業では埋まらない。埋めるには実機で動かすしかなく、0.4 に反して所有者の宿題を増やす。段階 6 の 1 回に束ねたとしても、そこで「落ちた」と分かれば、それまでの段階（取得器、テキスト層、3b の作り直し）が無駄になる。dmeng は少なくとも同じ 6GB 級で動いた実測があるので、この危険が小さい。
- 切り替えの費用は関門の削減分より大きい。モデルが Qwen4 に替わり（ADR-054 / ADR-055 の対象が変わる）、マージ済みの 3a を作り替え、DL は約 9.5GB 増え、単体 18.3GB のファイルのレジュームを新しく書くかを決める必要がある。供給網の確認（バイナリとソースの一致）を本気でやろうとすると、CI のステップ追加という形で所有者作業が戻ってくる。

dmeng の側に残る危険も書いておく。段階 2 で Metal 構成を CMake で再現できない、初回ビルドが時間内に終わらない、といった問題はまだ起きうる。これには設計書 1 章の退路 (b)（ソースのベンダー）が既にあり、Corvelis へ移る理由にはならない。

## 7. 再検討の条件

次のどれかが起きたら、Corvelis（またはそれに相当する GGUF ＋ llama.cpp 系の方式）への切り替えを改めて検討する。どれも開発側で観測でき、実機は使わない。

1. 段階 2 で、(a) CMake からの XCFramework 化でも、(b) ソースのベンダーでも、device スライスの Metal 構成のビルドが CI で通らなかったとき。
2. Corvelis のリポジトリ（または第三者）が、6GB 機（iPhone 15 系など）での動作記録を、機種と数値つきで公開したとき。
3. phone-store / dmeng の上流が、当方のピンを取り直せない形で消えた、またはライセンスを変えたとき。

所有者が段階 2 の Web UI 作業をしないと決めた場合は、条件ではなく前提が変わるので、本書の比較をやり直す。

## 8. dmeng を維持する場合に要る変更

計画・設計の中身は変えない。要るのは記録だけである。

- ADR-056: 本書の比較を経て dmeng を維持したこと、決め手（2 章）、再検討の条件（7 章）を記録する。
- ADR-055: 変更は要らない。状態欄から ADR-056 を参照する 1 行を足すかは、ADR を書くときに決める。
- 計画: 段階 2 の Task 2-1 から再開する。変更は無い。
- 設計書 10 章: 再検討の条件を未確認事項と並べて置くかは任意（ADR-056 にあれば足りる）。
- PR #26: そのまま残し、段階 2 のマージ後に 3b として進める。

## 9. Corvelis に切り替える場合に要る変更

推奨は維持だが、判断の材料として、切り替える場合に要る変更を段階・章ごとに挙げる。

### 9.1 計画の段階ごと

- 段階 0（完了済み）: 変更なし。
- 段階 1（完了済み）: 作り直しがある（5.3）。
  - `BigModel` の定数を Qwen4 の GGUF に替える（リポジトリ ID、revision、2 ファイルの名前・サイズ・SHA-256、合計 29,809,193,248 バイト、表示名、ライセンス）。`profileName` を外す。
  - 取得器をマニフェスト駆動から固定のファイル一覧に替える。照合は `ManifestModelVerifier.verify` を流用する。照合済みの印の中身を決め直す。
  - 必要な空き（1.5 倍で 44,713,789,872 バイト、または規則の見直し）を決める。
  - ファイル内レジューム（Range）を新しく書くかを決める。書かなければ最悪 18,288,935,008 バイトの取り直しを受け入れる。
  - `BigModelStoreTests` の取得器寄りのテストを書き直し、`MovedStoreManifestTests` と `MovedStoreManifest` を外す。
  - 量子化の種類（UD-IQ3_S / UD-Q4_K_M / JA-NoZhLeak）のどれを採るかを決める。JA-NoZhLeak は別リポジトリ（mattyatea）で、取得元が 2 つになる。
- 段階 2: 中身が入れ替わる。
  - `project.yml` に `PocketQwen` パッケージとターゲット依存を足し、`App/Package.resolved` にピンを書く。`ios-ci.yml` と `codemagic.yaml` の変更は要らない（バイナリをそのまま使う場合）。
  - `ci/build-dmeng-xcframework.sh`、`Dmeng.swift` の写し、`DmengLinkTests` は作らない。代わりにリンク確認のテスト（たとえばシミュレータで読み込みが弾かれること）を書く。
  - バイナリとソースの一致を確かめる工程を入れるかを決める。入れるなら CI でのビルドが要り、`ios-ci.yml` の変更（所有者作業）が戻る。
- 段階 3a（完了済み）: テキスト層の抽象を作り替える（5.5）。`BigModeEngine` をメッセージ単位に替え、`BigModeTextClient` を `QwenSession` のアダプタにし、`TokenizerBigModePrompt` を外す。`BigModeRuntime` のメモリ警告を解放だけにする。テストの一部を書き直す。
- 段階 3b: `DmengBigModeEngine` の代わりに `PocketQwen` の具象（モデルのファイル一覧を `QwenModelFiles` に渡し、`QwenError` を当方の固定文言に写す）を書く。テストは新しく書く。
- 段階 4: ほぼ変わらない。`NetworkIsolationTests` の追加も同じ。
- 段階 5: 確認ダイアログの数値（約 29.8GB、必要な空き）、モデル名（Qwen4-35B-A3B）、ライセンス名を替える。
- 段階 6: 変わらない。ただし 6GB 機での材料が無いまま実機確認に入るので、「日誌を 1 件要約して落ちない」が満たされない見込みは dmeng より高い。

### 9.2 設計書の章ごと

- 冒頭・背景・範囲: モデル名を Qwen4-35B-A3B に、エンジンを Corvelis に替える。
- 1 章（dmeng の組み込み方式）: 全面的に書き替える（パッケージ依存、ピン、供給網の確認方針、自前ビルドへ移る道）。
- 2 章（オーナーの Web UI 作業）: 外す。一致の確認を CI で行うなら、その差分に置き換える。
- 3 章（DL と保管）: 取得元、ファイル構成、容量、レジューム、照合済みの印を書き替える。`.dmeng/` の節は外し、派生ファイルを書かないことと prefix がメモリ内だけであることを書く。
- 3a 章: API の前提を書き替える。Tokenizers の節は不要になる。サンプリングは `QwenOptions` への写し方を書く。
- 4 章（entitlement）: 変わらない。
- 5 章: 表示名、容量の文言、ライセンス名を替える。
- 6 章（排他とメモリ）: メモリ警告時の縮小順序を「解放のみ」に替え、生成中の解放の順序（取り消してから `release()`）を書く。
- 7 章: `QwenError` / `QwenSessionError` から当方の文言への写し方を足す。ネイティブのログ（`QwenRuntime.mm` の `NSLog` と、`llama-moe-slot.cpp` の stderr への診断出力）に本文が出ないことの確認を足す。
- 8 章: 通信 API の grep をビルドのたびに行う前提が崩れる（ビルドしない）ので、ピンを上げるときにソースを grep する手順と、バイナリについては一致の確認が前提になることを書く。
- 10 章: 本書 10 章の Corvelis 固有の項目を足す。

### 9.3 PR #26 の扱い

閉じる。`DmengBigModeEngineTests` は dmeng の形に依存しており流用できない。Corvelis 用の RED テストは段階 3b で新しい PR にする。

### 9.4 ADR

- ADR-056 を新しく書き、エンジンを dmeng から Corvelis に、モデルを Qwen3.6-35B-A3B から Qwen4-35B-A3B に替えたことを記録する。
- ADR-055 の決定（「土台は B（dmeng / prefetchable-store 方式）とする」「dmeng の組み込みは (a) XCFramework 化を採り、`ios-ci.yml` の変更は所有者が GitHub の Web UI で適用する」）が覆るので、ADR-055 の状態欄に ADR-056 で置き換えた旨の追記が要る。
- ADR-054 / ADR-055 の例外（要件 0.2 / 0.3）は Qwen3.6-35B-A3B を対象にしている。Qwen4 に替えても例外が続くことを、所有者の判断として ADR-056 に書く。

## 10. 未確認事項

端末・性能
- iPhone 15（無印）での動作と実測（両方式とも。dmeng の実測は 15 Plus）。5.1
- Corvelis の 6GB 機での動作。ゲート撤廃後の確認記録が無い。5.1
- iPhone 15 で `os_proc_available_memory()` が返す値と、Corvelis がどの分岐（スロット窓、バッチ上限）で動くか。5.1
- Corvelis のスロット窓 16 のときの常駐量と、mmap したページのフットプリントへの数えられ方。5.1
- Corvelis の速度（tok/s）。公表値が無い。両方式の iPhone での prefill 速度。5.7
- increased-memory-limit entitlement が iPhone 15（無印）で使えるか、上限はいくつか（検討書から継続）。5.1

仕組み
- Corvelis の先読み（lookahead prefetch）、prewarm、park が出荷構成で使われているか。読んだ範囲では使われていないように見える。3.2
- Corvelis に dmeng の fast に当たる仕組みが無いか（llama-moe-slot.cpp は全部は読んでいない）。5.2

モデル
- Qwen4-35B-A3B と Qwen3.6-35B-A3B の、日本語の日誌要約の質の差。3.2
- 元の Qwen4-35B-A3B のライセンス文（Corvelis の `NOTICE` は Unsloth の配布物を Apache-2.0 と書く）。5.6

組み込み・供給網
- Corvelis の同梱バイナリが同リポジトリのソースから作られたか（再ビルドして比べていない）。ビルドが再現可能か。5.4
- 当方の CI ランナー（xcode-27）に CocoaPods と Metal Shading Language 4.0 の Metal Toolchain があるか。5.4
- `PocketQwen` が当方の CI（XcodeGen、strict concurrency、版ずれ検査）でそのまま通るか。5.4
- dmeng の Metal 構成を CMake で再現できるか、初回ビルドの所要時間（設計書 10 章から継続）。5.4

本書の作業で読めなかったもの
- Corvelis の `git log` と `git show 63c5e01`。コミット数、作成日、ゲート撤廃の差分は依頼文の記録による。1 章、5.1
- PR #26 の `DmengBigModeEngineTests.swift` の中身。計画書 3b と依頼文の要約による。5.5
- 著者の「9 割ネタで作ってます」の出典（リポジトリ内には無い）。5.4

## 出典

- 当方: `docs/decisions.md`（ADR-054 / ADR-055）、`docs/moe-streaming-study-2026-12-05.md`、`docs/moe-streaming-spike-results-2026-12-05.md`、`docs/superpowers/specs/2026-12-06-moe-big-mode-design.md`、`docs/superpowers/plans/2026-12-06-moe-big-mode.md`、`App/PocketAgent/BigMode/`（`BigModel.swift`、`BigModelStore.swift`、`BigModeEngine.swift`、`BigModeTextClient.swift`、`BigModeRuntime.swift`）、`App/PocketAgentTests/BigModelStoreTests.swift`。
- Corvelis/Qwen4-iPhone（clone、HEAD b7f0511、2026-12-07 実読）: `Package.swift`、`Sources/PocketQwen/QwenSession.swift`、`Sources/PocketQwen/QwenTypes.swift`、`Tests/PocketQwenTests/QwenSessionTests.swift`、`packages/qwen_runtime/ios/Classes/QwenRuntime.mm`、`QwenRuntimePlugin.mm`、`qwen_runtime.podspec`、`third_party/llama.cpp/include/llama.h`、`src/llama-moe-slot.h`、`src/llama-moe-slot.cpp`（一部）、`src/llama-context.cpp`（一部）、`src/llama-model.cpp`（一部）、`UPSTREAM.md`、`lib/data/model_store.dart`、`scripts/build_swift_framework.py`、`ios/Runner/Runner.entitlements`、`.github/workflows/checks.yml`、`README.md`、`README.en.md`、`CHANGELOG.ja.md`、`NOTICE`、`assets/licenses/`、`Frameworks/PocketQwenNative.xcframework`（ファイルサイズ）。
- phone-store の数値（6GB 級の実測）は、検討書とスパイク結果の文書を経由した phone-store HF README の記述。
