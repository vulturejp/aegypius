import GitKit
import SwiftUI

/// Clones a Go project from an existing git repository (HTTPS), as a new
/// project with source control. The only network access is the clone the
/// user starts here.
struct CloneRepositoryView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var sourceControl: SourceControl
    @Environment(\.dismiss) private var dismiss

    @State private var url = ""
    @State private var username = ""
    @State private var token = ""
    @State private var cancellation: CloneCancellation?
    @State private var progress: CloneProgress?
    @State private var error: String?
    @FocusState private var urlFocused: Bool

    private var isCloning: Bool { cancellation != nil }
    private var projectName: String? { SourceControl.projectName(forCloneURL: url) }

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
                    .submitLabel(.go)
                    .focused($urlFocused)
                    .onSubmit(clone)
                } header: {
                    Text("リポジトリの URL")
                } footer: {
                    if let projectName, !isCloning {
                        Text("「\(projectName)」プロジェクトとして複製します。")
                    } else {
                        Text("HTTPS の URL を入力します。最上位に go.mod があるリポジトリ（Go のプロジェクト）を複製できます。")
                    }
                }

                Section {
                    TextField("ユーザー名", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("パスワードまたはトークン", text: $token)
                        .textContentType(.password)
                } header: {
                    Text("認証")
                } footer: {
                    Text("公開されているリポジトリでは不要です。GitHub ではパスワードの代わりに個人用アクセストークンを使います。入力した内容は保存されません。")
                }

                if isCloning {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            if let fraction {
                                ProgressView(value: fraction)
                            } else {
                                ProgressView(value: 0)
                            }
                            Text(phaseText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .disabled(isCloning)
            .navigationTitle("リポジトリを複製")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // While cloning: stops it (nothing is left behind).
                    Button(role: .cancel) {
                        if let cancellation { cancellation.cancel() } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm, action: clone)
                        .disabled(projectName == nil || isCloning)
                }
            }
            .alert("複製できません", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
        .interactiveDismissDisabled(isCloning)
        .onAppear {
            urlFocused = true
            #if DEBUG
            // UI-test hook: `-clone <url>` fills in the URL.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-clone"), i + 1 < args.count { url = args[i + 1] }
            if args.contains("-clonestart") { clone() }
            #endif
        }
    }

    private var fraction: Double? {
        guard let p = progress, p.total > 0 else { return nil }
        return Double(p.completed) / Double(p.total)
    }

    private var phaseText: String {
        guard let p = progress else { return String(localized: "接続しています…") }
        switch p.phase {
        case .receiving:
            let size = p.receivedBytes.formatted(.byteCount(style: .file))
            return String(localized: "オブジェクトを受信しています… \(p.completed) / \(p.total)（\(size)）")
        case .resolving:
            return String(localized: "差分を処理しています… \(p.completed) / \(p.total)")
        case .checkingOut:
            return String(localized: "ファイルを展開しています… \(p.completed) / \(p.total)")
        }
    }

    private func clone() {
        guard let projectName, !isCloning else { return }
        let destination = workspace.newProjectURL(named: projectName)
        let credentials = token.isEmpty ? nil : Credentials(username: username, password: token)
        let cancellation = CloneCancellation()
        self.cancellation = cancellation
        progress = nil
        Task {
            do {
                try await sourceControl.clone(url: url, into: destination, credentials: credentials,
                                              cancellation: cancellation) { p in
                    Task { @MainActor in
                        if self.cancellation === cancellation { progress = p }
                    }
                }
                self.cancellation = nil
                workspace.open(project: destination)
                sourceControl.refresh(delay: 0)
                dismiss()
            } catch {
                self.cancellation = nil
                if !cancellation.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
