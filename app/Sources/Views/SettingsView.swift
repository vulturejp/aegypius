import SwiftUI

/// The app's settings in one place (the editor's ⋯ › Settings, ⌘,), laid out
/// like iOS Settings: the editor, files (iCloud Drive), and source control
/// (the GitHub account, the commit author, other servers' credentials). Commands stay in the ⋯ menu: Format, Comment, Hide the
/// console while typing, Help and About.
struct SettingsView: View {
    enum Page: Hashable { case keyBar }

    /// Files are kept in iCloud Drive; changing it moves them (confirmed first).
    let isICloud: Bool
    var onSetICloud: (Bool) -> Void
    @State var path: [Page] = []

    @AppStorage(AppSettings.fontScaleKey) private var fontScale = 1.0
    @AppStorage(AppSettings.wrapLinesKey) private var wrapLines = false
    @AppStorage(AppSettings.hideLineNumbersKey) private var hideLineNumbers = false
    @AppStorage(AppSettings.showCompletionsKey) private var showCompletions = true
    @AppStorage(AppSettings.hideKeyBarKey) private var hideKeyBar = false
    @State private var confirmICloud: Bool?
    // Source control: the GitHub account (app-wide), the commit author.
    @State private var account = GitHubAccount.current
    @State private var otherHosts: [String] = []
    @State private var showAddToken = false
    @State private var confirmRemoveToken = false
    @AppStorage(SourceControl.authorNameKey) private var authorName = ""
    @AppStorage(SourceControl.authorEmailKey) private var authorEmail = ""
    @AppStorage(SourceControl.useGitHubAuthorKey) private var useGitHubAuthor = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("エディタ") {
                    Stepper {
                        LabeledContent("文字の大きさ") {
                            Text(verbatim: "\(Int((fontScale * 100).rounded()))%")
                                .monospacedDigit()
                        }
                    } onIncrement: {
                        step(1)
                    } onDecrement: {
                        step(-1)
                    }
                    Toggle("右端で折り返す", isOn: $wrapLines)
                    Toggle("行番号を表示", isOn: Binding(get: { !hideLineNumbers }, set: { hideLineNumbers = !$0 }))
                    Toggle("入力候補を表示", isOn: $showCompletions)
                    NavigationLink(value: Page.keyBar) {
                        LabeledContent("キーボードの上のキー", value: hideKeyBar ? String(localized: "オフ") : "")
                    }
                }

                Section {
                    Toggle("iCloud Drive に保存", isOn: Binding(get: { isICloud }, set: { confirmICloud = $0 }))
                } header: {
                    Text("ファイル")
                } footer: {
                    Text("オンにすると、ファイルとプロジェクトを「iCloud Drive › \(AppInfo.name)」に移動し、同じ Apple アカウントのほかのデバイスと同期します。")
                }

                Section {
                    if let account {
                        HStack(spacing: 14) {
                            AsyncImage(url: account.avatarURL) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable()
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(width: 56, height: 56)
                            .clipShape(.circle)
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.name ?? account.login)
                                    .font(.title3.weight(.semibold))
                                Text(verbatim: "@\(account.login) · github.com")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    } else {
                        Button("アクセストークンを追加…") { showAddToken = true }
                    }
                } header: {
                    Text(verbatim: "GitHub")
                } footer: {
                    Text("すべてのプロジェクトの github.com へのプッシュとプルに使われます。")
                }

                Section {
                    if let account {
                        Toggle("GitHub アカウントを使う", isOn: $useGitHubAuthor)
                        if useGitHubAuthor {
                            LabeledContent("名前", value: account.login)
                            LabeledContent("メールアドレス", value: account.commitEmail)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    if account == nil || !useGitHubAuthor {
                        TextField("名前", text: $authorName)
                            .textContentType(.name)
                        TextField("メールアドレス", text: $authorEmail)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("コミットの作成者")
                } footer: {
                    if account != nil && useGitHubAuthor {
                        Text("GitHub のユーザー ID と、GitHub が用意する非公開のメールアドレスで記録します。GitHub はこのアドレスでコミットをアカウントに結び付けます。")
                    } else {
                        Text("コミットに記録されます。リポジトリを公開すると、ほかの人にも表示されます。")
                    }
                }

                if !otherHosts.isEmpty {
                    Section {
                        ForEach(otherHosts, id: \.self) { host in
                            Label(host, systemImage: "key")
                                .swipeActions {
                                    Button("削除", systemImage: "trash", role: .destructive) { forget(host) }
                                }
                                .contextMenu {
                                    Button("削除", systemImage: "trash", role: .destructive) { forget(host) }
                                }
                        }
                    } header: {
                        Text("ほかのサーバー")
                    } footer: {
                        Text("プッシュやプルのときに保存した認証情報です。")
                    }
                }

                // As in Settings: Sign Out on its own, last, centered.
                if account != nil {
                    Section {
                        Button(role: .destructive) {
                            confirmRemoveToken = true
                        } label: {
                            Text("トークンを削除")
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .keyBar: KeyBarSettingsView()
                }
            }
        }
        .sheet(isPresented: $showAddToken) {
            GitHubTokenView { signedIn in account = signedIn }
        }
        .alert("GitHub のトークンを削除しますか？", isPresented: $confirmRemoveToken) {
            Button("キャンセル", role: .cancel) {}
            Button("削除", role: .destructive) {
                withAnimation {
                    GitHubAccount.remove()
                    account = nil
                }
            }
        } message: {
            Text("このデバイスのキーチェーンから削除されます。プッシュとプルには、もう一度トークンの追加が必要です。GitHub 上のトークンは削除されません。")
        }
        .onAppear {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-addtoken") { showAddToken = true }
            if args.contains("-fakegithub") {
                GitHubAccount.addForUITests()
                account = GitHubAccount.current
            }
            if args.contains("-removetoken") {
                Task {
                    try? await Task.sleep(for: .seconds(1)) // after the sheet is up
                    confirmRemoveToken = true
                }
            }
            #endif
            reloadHosts()
        }
        .alert(confirmICloud == true ? "ファイルを iCloud Drive に移動しますか？" : "ファイルを\(AppInfo.thisDevice)に戻しますか？",
               isPresented: Binding(get: { confirmICloud != nil }, set: { if !$0 { confirmICloud = nil } })) {
            Button("キャンセル", role: .cancel) { confirmICloud = nil }
            Button(confirmICloud == true ? "iCloud Drive に移動" : "\(AppInfo.thisDevice)に移動") {
                if let on = confirmICloud {
                    // Close Settings: the move shows its progress in the toolbar.
                    onSetICloud(on)
                    dismiss()
                }
                confirmICloud = nil
            }
        } message: {
            Text(confirmICloud == true
                 ? "すべてのファイルとプロジェクトを「iCloud Drive › \(AppInfo.name)」に移動し、同じ Apple アカウントのほかのデバイスと同期します。ダウンロードしたパッケージ（Modules）は\(AppInfo.thisDevice)に保存されたままです。"
                 : "iCloud Drive のファイルとプロジェクトを「\(AppInfo.onThisDevice) › \(AppInfo.name)」に移動します。ほかのデバイスからは参照できなくなります。")
        }
    }

    private func forget(_ host: String) {
        CredentialStore.delete(host: host)
        reloadHosts()
    }

    private func reloadHosts() {
        otherHosts = CredentialStore.savedHosts().filter { $0 != GitHubAccount.host }
    }

    private func step(_ direction: Int) {
        fontScale = AppSettings.fontScale(fontScale, step: direction)
    }
}
