# DmengKit

`Dmeng.swift` は [jalenluorion/prefetchable-store](https://github.com/jalenluorion/prefetchable-store) のコミット `c391baa73a53d4b26df27a213e616c9d029dcf3d` にある `apps/ios/DmengKit/Dmeng.swift` を取り込んだものです。ライセンスは MIT です。

## 上流との差分

- ファイル冒頭に上流の `LICENSE` をコメントとして追加しました。
- Swift コード全体を `#if canImport(dmeng)` で囲みました。
- XCFramework のモジュール名に合わせ、`@_exported import CDmeng` を `@_exported import dmeng` に置き換えました。

strict concurrency 対応には上流の既存の `Sendable` 宣言を使っています。`SWIFT_STRICT_CONCURRENCY: complete` でのビルドは CI で確認します。

ピンを更新するときは、新しいコミットから `Dmeng.swift` を写し直し、上記の差分を再適用します。
