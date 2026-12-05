import SwiftUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        Image("AboutIcon")
                            .resizable()
                            .frame(width: 64, height: 64)
                            .clipShape(.rect(cornerRadius: 14, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AppInfo.name).font(.title2.bold())
                            Text("バージョン \(AppInfo.version)").foregroundStyle(.secondary)
                            Text(verbatim: "© 2026 vulture.jp").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("制限事項") {
                    Label("os/exec・syscall・unsafe・cgo は使えません。これらを使う外部パッケージも動きません。",
                          systemImage: "xmark.circle")
                    Label("インタプリタで実行するため、ビルドした Go より遅くなります。",
                          systemImage: "tortoise")
                    Label("実行時間の上限は「実行設定」で変えられます（初期値 5 秒）。",
                          systemImage: "timer")
                }
                .font(.callout)
                Section("ライセンス") {
                    ForEach(License.all) { lic in
                        NavigationLink {
                            LicenseDetailView(license: lic)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(lic.name).font(.footnote)
                                Text(lic.kind).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("このアプリについて")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}

struct LicenseDetailView: View {
    let license: License

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(license.copyright).font(.subheadline.weight(.semibold))
                if let note = license.note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let url = license.homepage {
                    Text(url).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Divider()
                Text(license.text)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(license.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Third-party notices. Full license texts are bundled in Resources/Licenses.
struct License: Identifiable {
    var id: String { file }
    let name: String
    let kind: LocalizedStringKey
    let copyright: String
    /// How this app uses it (changes made), if anything to say.
    var note: LocalizedStringKey? = nil
    let homepage: String?
    let file: String

    var text: String {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt"),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return s
    }

    static let all: [License] = [
        License(name: AppInfo.name, kind: "MIT License", copyright: "Copyright (c) 2026 vulture.jp",
                homepage: nil, file: "app"),
        License(name: "Yaegi v2", kind: "Apache License 2.0・変更して使用",
                copyright: "Copyright 2026 Traefik Labs SAS",
                note: "v2.0.1 を iOS 用に変更しています（標準入力・引数・main の実行など）。",
                homepage: "https://github.com/traefik/yaegi", file: "yaegi"),
        License(name: "The Go Programming Language", kind: "BSD 3-Clause License",
                copyright: "Copyright 2009 The Go Authors.",
                homepage: "https://go.dev", file: "go"),
        License(name: "gomobile (golang.org/x/mobile)", kind: "BSD 3-Clause License",
                copyright: "Copyright 2009 The Go Authors.",
                homepage: "https://pkg.go.dev/golang.org/x/mobile", file: "gomobile"),
        License(name: "golang.org/x/mod, sync, sys, tools", kind: "BSD 3-Clause License",
                copyright: "Copyright 2009 The Go Authors.",
                homepage: "https://pkg.go.dev/golang.org/x", file: "golang-x"),
        License(name: "Runestone", kind: "MIT License", copyright: "Copyright (c) 2021 Simon Støvring",
                homepage: "https://github.com/simonbs/Runestone", file: "runestone"),
        License(name: "TreeSitterLanguages", kind: "MIT License", copyright: "Copyright (c) 2021 Simon Støvring",
                homepage: "https://github.com/simonbs/TreeSitterLanguages", file: "treesitterlanguages"),
        License(name: "tree-sitter", kind: "MIT License", copyright: "Copyright (c) 2018-2023 Max Brunsfeld",
                homepage: "https://github.com/tree-sitter/tree-sitter", file: "tree-sitter"),
        License(name: "tree-sitter-go", kind: "MIT License", copyright: "Copyright (c) 2014 Max Brunsfeld",
                homepage: "https://github.com/tree-sitter/tree-sitter-go", file: "tree-sitter-go"),
        License(name: "SQLite (modernc.org/sqlite)", kind: "パブリックドメイン・BSD 3-Clause ほか",
                copyright: "SQLite: public domain. Copyright (c) 2017 The Sqlite Authors",
                note: "Go のプログラムの database/sql から使えるよう、変更せずに組み込んでいます。依存パッケージ（modernc.org/libc など）のライセンスも含みます。",
                homepage: "https://gitlab.com/cznic/sqlite", file: "sqlite"),
        License(name: "libgit2", kind: "GPL v2（リンク例外付き）",
                copyright: "Copyright (C) the libgit2 contributors",
                note: "v1.9.7 を変更せずに使用しています。同梱の zlib・PCRE・llhttp などのライセンスも含みます。",
                homepage: "https://libgit2.org", file: "libgit2"),
    ]
}
