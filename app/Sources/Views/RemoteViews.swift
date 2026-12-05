import GitKit
import SwiftUI

/// The remote of a project and its Pull / Push buttons, above the changes
/// and the history in Source Control.
struct SyncBar: View {
    let state: ProjectGitState
    let syncing: RemoteAction?
    let result: String?
    var onAddRemote: () -> Void
    var onPull: () -> Void
    var onPush: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Label {
                    Text(state.remoteURL.map(Self.shortName) ?? String(localized: "リモートなし"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "network")
                }
                .font(.subheadline)
                .foregroundStyle(state.remoteURL == nil ? .secondary : .primary)
                Spacer(minLength: 8)
                if state.remoteURL == nil {
                    Button("リモートを追加…", action: onAddRemote)
                        .buttonStyle(.glass)
                } else if let syncing {
                    ProgressView()
                    Text(syncing == .push ? "プッシュしています…" : "プルしています…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Button("プル", systemImage: "arrow.down", action: onPull)
                        .buttonStyle(.glass)
                    pushButton
                }
            }
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var pushButton: some View {
        let ahead = state.sync?.ahead ?? 0
        let button = Button(action: onPush) {
            Label(ahead > 0 ? "プッシュ（\(ahead)）" : "プッシュ", systemImage: "arrow.up")
                .monospacedDigit()
        }
        if ahead > 0 {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass)
        }
    }

    private var detail: String? {
        if let result { return result }
        guard state.remoteURL != nil, let sync = state.sync else { return nil }
        if !sync.isPublished {
            return sync.ahead > 0 ? String(localized: "このブランチはまだリモートにありません。") : nil
        }
        if sync.ahead > 0 { return String(localized: "プッシュしていないコミットが \(sync.ahead) 件あります。") }
        if sync.behind > 0 { return String(localized: "プルしていないコミットが \(sync.behind) 件あります。") }
        return nil
    }

    /// "https://github.com/user/repo.git" → "github.com/user/repo".
    static func shortName(_ url: String) -> String {
        var s = url
        for prefix in ["https://", "http://"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s
    }
}

/// Adds or changes the remote ("origin") of a project.
struct RemoteForm: View {
    let current: String?
    var onSave: (String) -> Void
    @State private var url = ""
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var trimmed: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isValid: Bool { CredentialStore.host(of: trimmed) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $url, prompt: Text(verbatim: "https://github.com/user/repo.git")) {
                        Text("URL")
                    }
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                } header: {
                    Text("リポジトリの URL")
                } footer: {
                    Text("プッシュ先とプル元の HTTPS の URL です。GitHub では、先に空のリポジトリを作成しておきます。")
                }
            }
            .navigationTitle(current == nil ? "リモートを追加" : "リモート")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        onSave(trimmed)
                        dismiss()
                    }
                    .disabled(!isValid || trimmed == current)
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            url = current ?? ""
            focused = true
        }
    }
}

/// Asks for the user name and token of a remote's host, when the remote
/// wants them (none saved, or the saved ones were refused).
struct CredentialForm: View {
    let request: SourceControl.CredentialRequest
    var onSubmit: (Credentials, _ save: Bool) -> Void
    @State private var username = ""
    @State private var token = ""
    @State private var save = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ユーザー名", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("パスワードまたはトークン", text: $token)
                        .textContentType(.password)
                    Toggle("このデバイスに保存", isOn: $save)
                } header: {
                    Text(request.host)
                } footer: {
                    Text(request.refused
                         ? "認証に失敗しました。ユーザー名とトークンを確認してください。GitHub では、リポジトリへの書き込み権限がある個人用アクセストークンが必要です。"
                         : "このリモートには認証が必要です。GitHub ではパスワードの代わりに個人用アクセストークンを使います。保存すると、キーチェーンに保存されて次回から自動で使われます。")
                }
            }
            .navigationTitle("認証")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        onSubmit(Credentials(username: username.trimmingCharacters(in: .whitespaces), password: token), save)
                        dismiss()
                    }
                    .disabled(token.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            username = CredentialStore.load(host: request.host)?.username ?? ""
        }
    }
}
