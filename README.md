<p align="center"><img src="docs/icon/AppIcon-rounded.svg" alt="Aegypius" width="128"></p>

<h1 align="center">Aegypius</h1>

<p align="center">
  <a href="https://apps.apple.com/jp/app/aegypius/id6840519674?l=en-US"><img src="docs/badges/en.svg" alt="Download on the App Store" height="40"></a>
  <br>
  <a href="README.ja.md">日本語</a> · <a href="https://vulture.jp/en/aegypius/">Website</a>
</p>

A Go editor for iPhone and iPad. Programs run locally, interpreted by a patched
[yaegi v2](https://github.com/traefik/yaegi).

Runs most of the standard library, net/http included (client and server),
with stdin, flags, multi-file projects with a go.mod, `go test`, gofmt,
completion and type errors while typing. Third-party modules are fetched from
proxy.golang.org when you ask, checked against sum.golang.org and kept in the
project's vendor directory. cgo, unsafe, syscall and os/exec are not
available.

iOS / iPadOS 26 or later.

## Building

Needs Go 1.22+, Xcode and xcodegen.

```sh
./scripts/prepare-yaegi-v2.sh      # yaegi v2.0.1 + patches/ -> build/yaegi-v2
(cd core && go test ./...)

go install golang.org/x/mobile/cmd/gomobile@latest golang.org/x/mobile/cmd/gobind@latest
gomobile init
./scripts/build-xcframework.sh     # -> build/Playground.xcframework

cd app && xcodegen generate && open Aegypius.xcodeproj
```

`PLAYGROUND_ONLINE=1 go test -run Examples ./playground` also downloads real
modules and runs `examples/`.

The app name, bundle ID, version and team ID are in `app/Config/App.xcconfig`.
iCloud Drive needs a paid team and the container `iCloud.<bundle ID>`; the key of
`NSUbiquitousContainers` in `app/project.yml` has to match the bundle ID.

## Layout

    core/playground   Go side: run, check, format, complete, test, modules
    patches/          changes to yaegi v2 (iOS build, stdin and args, stopping)
    app/              SwiftUI app, generated with xcodegen
    examples/         programs checked against the real Go toolchain
    docs/icon/        app icon source

[Support](https://vulture.jp/en/aegypius/support/) · [Privacy Policy](https://vulture.jp/en/aegypius/privacy/)

## License

MIT, see [LICENSE](LICENSE). Third-party licenses are in
`app/Resources/Licenses` and in the app's About screen.
