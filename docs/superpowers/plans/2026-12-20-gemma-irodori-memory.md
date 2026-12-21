# Gemma と Irodori のメモリ停止修正

[設計](../specs/2026-12-20-gemma-irodori-memory-design.md) に従う。依存ピンを維持し、作業ツリーに差分を残す。

1. `GemmaIrodoriValidationPolicyTests` に既定モード、実行計画、開始前の見積もりと境界、警告と下限の遷移、停止後の記録保持のテストを書く。
2. `GemmaIrodoriValidationPolicy.swift` に MLX 非依存のモード、順序計画と状態機械を実装する。
3. `GemmaIrodoriValidationRun` で計画を実行し、キャンセル完了後にモデルを解放する。測定とキャッシュ設定を実行単位で管理する。画面にモード選択、開始前判定、警告対応と停止の記録を接続する。
4. ADR-060 と既存の実機手順を更新し、PR #31 の再開操作とログ項目を差分で点検する。シミュレータテスト、実機向けビルドと RED / GREEN の確認は GitHub Actions で扱う。
