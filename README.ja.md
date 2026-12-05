<p align="center"><img src="docs/icon/AppIcon-rounded.svg" alt="Aegypius" width="128"></p>

<h1 align="center">Aegypius</h1>

<p align="center">
  <a href="https://apps.apple.com/jp/app/aegypius/id6840519674"><img src="docs/badges/ja.svg" alt="App Store でダウンロード" height="40"></a>
  <br>
  <a href="README.md">English</a> · <a href="https://vulture.jp/aegypius/">Webサイト</a>
</p>

iPhone と iPad で使う Go のエディタです。プログラムは、パッチを当てた
[yaegi v2](https://github.com/traefik/yaegi) のインタプリタでローカルに実行します。

標準ライブラリの大部分（net/http のクライアントとサーバーを含む）、標準入力、flag、go.mod のある複数ファイルのプロジェクト、`go test`、gofmt、入力中の補完と型エラーの表示に対応しています。外部モジュールは、ダウンロードを指示したときに proxy.golang.org から取得し、sum.golang.org で検証してプロジェクトの vendor に置きます。cgo、unsafe、syscall、os/exec は使えません。

iOS / iPadOS 26 以降。

## ビルド

Go 1.22 以降、Xcode、xcodegen が必要です。

```sh
./scripts/prepare-yaegi-v2.sh      # yaegi v2.0.1 に patches/ を当てて build/yaegi-v2 を作る
(cd core && go test ./...)

go install golang.org/x/mobile/cmd/gomobile@latest golang.org/x/mobile/cmd/gobind@latest
gomobile init
./scripts/build-xcframework.sh     # build/Playground.xcframework を作る

cd app && xcodegen generate && open Aegypius.xcodeproj
```

`PLAYGROUND_ONLINE=1 go test -run Examples ./playground` を実行すると、実際のモジュールをダウンロードして `examples/` も動かします。

アプリ名、Bundle ID、バージョン、チーム ID は `app/Config/App.xcconfig` にあります。iCloud Drive を使うには有料のチームと、コンテナ `iCloud.<Bundle ID>` が必要です。`app/project.yml` の `NSUbiquitousContainers` のキーは Bundle ID に合わせてください。

## 構成

    core/playground   Go 側：実行、チェック、整形、補完、テスト、モジュール
    patches/          yaegi v2 への変更（iOS 向けビルド、標準入力と引数、停止）
    app/              SwiftUI のアプリ（xcodegen で生成）
    examples/         本物の Go と出力を照合するプログラム
    docs/icon/        アプリアイコンの元データ

[サポート](https://vulture.jp/aegypius/support/) · [プライバシーポリシー](https://vulture.jp/aegypius/privacy/)

## ライセンス

MIT（[LICENSE](LICENSE)）。サードパーティのライセンスは `app/Resources/Licenses` と、アプリの「このアプリについて」にあります。
