import SwiftUI

/// Signs in to GitHub with a personal access token (checked with GitHub).
/// Shown from Accounts, and when a push or pull to github.com needs it.
struct GitHubTokenView: View {
    var onSignedIn: (GitHubAccount) -> Void
    @State private var token = ""
    @State private var isAdding = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    /// A fine-grained token (repositories and permissions chosen on GitHub).
    private static let newFineGrainedURL = URL(string: "https://github.com/settings/personal-access-tokens/new")!
    /// A classic token with the "repo" scope (every repository).
    private static let newClassicURL = URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Aegypius")!

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("個人用アクセストークン", text: $token)
                        .textContentType(.password)
                        .onSubmit(add)
                } footer: {
                    Text("トークンはこのデバイスのキーチェーンに保存されます。")
                }

                Section {
                    Link("従来のトークン（repo）を作成", destination: Self.newClassicURL)
                } header: {
                    Text("かんたんな方法")
                } footer: {
                    Text("repo の権限が選ばれた状態で開きます。そのまま作成して、上に貼り付けます。")
                }

                Section {
                    Link("Fine-grained トークンを作成", destination: Self.newFineGrainedURL)
                    TokenStep(number: 1, text: "「Repository access」で「Only select repositories」を選び、プッシュするリポジトリを選びます（「All repositories」でも可）。")
                    TokenStep(number: 2, text: "「Permissions」の「Add permissions」で「Contents」を追加し、「Access」を「Read and write」にします。")
                    TokenStep(number: 3, text: "「Generate token」で作成して、上に貼り付けます。")
                } header: {
                    Text("Fine-grained トークン")
                } footer: {
                    Text("「Public repositories」を選ぶと読み取り専用になり、「Read and write」は選べません（プッシュできません）。作成済みのトークンは、GitHub で「Edit」から同じように変更できます。")
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(isAdding)
            .navigationTitle("アクセストークン")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isAdding {
                        ProgressView()
                    } else {
                        Button(role: .confirm, action: add)
                            .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isAdding)
    }

    private func add() {
        guard !isAdding, !token.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isAdding = true
        error = nil
        Task {
            do {
                let account = try await GitHubAccount.add(token: token)
                onSignedIn(account)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            isAdding = false
        }
    }
}

/// One numbered step of making a token.
private struct TokenStep: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "\(number).circle.fill")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
