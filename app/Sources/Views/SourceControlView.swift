import GitKit
import SwiftUI

/// Source control of one project (a folder with a go.mod): its changes since
/// the last commit, committing and discarding them, and the history.
/// Single-file programs have no source control.
struct SourceControlView: View {
    let project: URL
    @ObservedObject var sourceControl: SourceControl
    /// Saves the open file, so that git sees what the editor shows.
    var onSave: () -> Void = {}
    /// Files were changed by git (discarded): the editor and sidebar reload.
    var onFilesChanged: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    enum Tab: Hashable { case changes, history }
    @State private var tab = Tab.changes
    /// Paths left out of the next commit (all changes are in by default).
    @State private var excluded: Set<String> = []
    @State private var message = ""
    @State private var discarding: FileChange?
    @State private var showAuthor = false
    /// What to do once the author is set (commit, or a pull that may merge).
    @State private var afterAuthor: AfterAuthor?
    @State private var showRemote = false

    enum AfterAuthor { case commit, pull }
    @State private var history: [Commit]?
    @State private var isCommitting = false
    @State private var path: [FileChange] = []
    @FocusState private var messageFocused: Bool

    private var state: ProjectGitState? { sourceControl.states[project] }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let state {
                    VStack(spacing: 0) {
                        SyncBar(state: state, syncing: sourceControl.syncing[project],
                                result: sourceControl.syncResult[project],
                                onAddRemote: { showRemote = true },
                                onPull: pull,
                                onPush: { Task { await sourceControl.perform(.push, project: project) } })
                        Divider()
                        switch tab {
                        case .changes: changes(state)
                        case .history: historyList
                        }
                    }
                } else {
                    noRepository
                }
            }
            .navigationTitle(project.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .navigationDestination(for: FileChange.self) { change in
                DiffView(project: project, change: change, sourceControl: sourceControl,
                         onDiscard: { discard(change) })
            }
        }
        .task {
            onSave()
            sourceControl.refresh(delay: 0)
            #if DEBUG
            // UI-test hooks: `-schistory` shows the history, `-scdiff` the first diff.
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-schistory") { tab = .history }
            if args.contains("-scpush") {
                try? await Task.sleep(for: .seconds(1.5))
                await sourceControl.perform(.push, project: project)
            }
            if args.contains("-scdiff") {
                try? await Task.sleep(for: .seconds(1))
                if let first = state?.changes.first { path = [first] }
            }
            #endif
        }
        .sheet(isPresented: $showRemote) {
            RemoteForm(current: state?.remoteURL) { url in
                Task { await sourceControl.setRemote(project, url: url) }
            }
        }
        .sheet(item: $sourceControl.credentialRequest) { request in
            if request.host == GitHubAccount.host {
                // The app-wide GitHub account (also in ⋯ › Accounts); then retry.
                GitHubTokenView { _ in
                    Task {
                        if await sourceControl.perform(request.action, project: request.project) {
                            onFilesChanged()
                        }
                    }
                }
            } else {
                CredentialForm(request: request) { credentials, save in
                    Task {
                        if await sourceControl.perform(request.action, project: request.project,
                                                       credentials: credentials, save: save) {
                            onFilesChanged()
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showAuthor, onDismiss: {
            if SourceControl.author != nil {
                switch afterAuthor {
                case .commit: commit()
                case .pull: pull()
                case nil: break
                }
            }
            afterAuthor = nil
        }) {
            GitAuthorForm()
        }
        .confirmationDialog("変更を取り消しますか？", isPresented: discardShown, titleVisibility: .visible,
                            presenting: discarding) { change in
            Button("変更を取り消す", role: .destructive) { discard(change) }
        } message: { change in
            Text(change.kind == .added
                 ? "\(change.path) は削除されます。この操作は取り消せません。"
                 : "\(change.path) は最後のコミットの内容に戻ります。この操作は取り消せません。")
        }
        .alert("エラー", isPresented: errorShown) {
            Button("OK") { sourceControl.lastError = nil }
        } message: {
            Text(sourceControl.lastError ?? "")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
        }
        if state != nil {
            ToolbarItem(placement: .principal) {
                Picker("表示", selection: $tab) {
                    Text("変更").tag(Tab.changes)
                    Text("履歴").tag(Tab.history)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            // Only this project's settings here; the account and the author
            // are app-wide (⋯ › Accounts in the editor).
            ToolbarItem(placement: .primaryAction) {
                Button(state?.remoteURL == nil ? "リモートを追加…" : "リモート…", systemImage: "network") {
                    showRemote = true
                }
            }
        }
    }

    // MARK: No repository

    private var noRepository: some View {
        ContentUnavailableView {
            Label("ソース管理を使っていません", systemImage: "arrow.triangle.branch")
        } description: {
            Text("このプロジェクトの変更を Git で記録します。記録はこのデバイスに保存され、iCloud Drive では同期されません。")
        } actions: {
            Button("リポジトリを作成") {
                Task { await sourceControl.createRepository(project) }
            }
            .buttonStyle(.glassProminent)
        }
    }

    // MARK: Changes

    @ViewBuilder
    private func changes(_ state: ProjectGitState) -> some View {
        if state.changes.isEmpty {
            ContentUnavailableView {
                Label("変更はありません", systemImage: "checkmark.circle")
            } description: {
                Text("最後のコミットから変更されたファイルはありません。")
            }
            .safeAreaInset(edge: .top) { branchHeader(state).padding() }
        } else {
            List {
                Section {
                    ForEach(state.changes) { change in
                        changeRow(change)
                    }
                } header: {
                    HStack {
                        branchHeader(state)
                        Spacer()
                        let all = excluded.isDisjoint(with: state.changes.map(\.path))
                        Button(all ? "すべて解除" : "すべて選択") {
                            excluded = all ? Set(state.changes.map(\.path)) : []
                        }
                        .font(.footnote)
                        .textCase(nil)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { composer(state) }
        }
    }

    /// The project and its branch (the title bar shows the tabs).
    private func branchHeader(_ state: ProjectGitState) -> some View {
        Label("\(project.lastPathComponent) · \(state.branch ?? String(localized: "（ブランチなし）"))",
              systemImage: "arrow.triangle.branch")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .textCase(nil)
    }

    private func changeRow(_ change: FileChange) -> some View {
        let included = !excluded.contains(change.path)
        return HStack(spacing: 12) {
            Button {
                if included { excluded.insert(change.path) } else { excluded.remove(change.path) }
            } label: {
                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(included ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(included ? "コミットに含める" : "コミットに含めない")
            NavigationLink(value: change) {
                ChangeLabel(change: change)
            }
        }
        .swipeActions {
            Button("変更を取り消す", systemImage: "arrow.uturn.backward", role: .destructive) { discarding = change }
        }
        .contextMenu {
            Button("変更を取り消す…", systemImage: "arrow.uturn.backward", role: .destructive) { discarding = change }
        }
    }

    private func composer(_ state: ProjectGitState) -> some View {
        let selected = state.changes.filter { !excluded.contains($0.path) }
        let canCommit = !selected.isEmpty && !trimmedMessage.isEmpty && !isCommitting
        return VStack(alignment: .leading, spacing: 10) {
            TextField("コミットメッセージ", text: $message, axis: .vertical)
                .lineLimit(1...5)
                .focused($messageFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.fill.tertiary, in: .rect(cornerRadius: 12))
            HStack {
                Text("\(selected.count) / \(state.changes.count) 件のファイル")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(action: commit) {
                    if isCommitting {
                        ProgressView()
                    } else {
                        Text("コミット")
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(!canCommit)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding()
        .background(.bar)
    }

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit() {
        guard let state else { return }
        guard SourceControl.author != nil else {
            afterAuthor = .commit
            showAuthor = true
            return
        }
        let changes = state.changes.filter { !excluded.contains($0.path) }
        guard !changes.isEmpty, !trimmedMessage.isEmpty else { return }
        onSave()
        isCommitting = true
        Task {
            if await sourceControl.commit(project, changes: changes, message: trimmedMessage + "\n") {
                message = ""
                excluded = []
                history = nil
                messageFocused = false
            }
            isCommitting = false
        }
    }

    /// Pulls (a merge commit needs the author, asked for first).
    private func pull() {
        guard SourceControl.author != nil else {
            afterAuthor = .pull
            showAuthor = true
            return
        }
        onSave()
        Task {
            if await sourceControl.perform(.pull, project: project) {
                history = nil
                onFilesChanged()
            }
        }
    }

    private func discard(_ change: FileChange) {
        Task {
            await sourceControl.discard(project, change: change)
            onFilesChanged()
        }
    }

    // MARK: History

    @ViewBuilder
    private var historyList: some View {
        Group {
            if let history, history.isEmpty {
                ContentUnavailableView {
                    Label("コミットはありません", systemImage: "clock")
                } description: {
                    Text("最初のコミットをすると、ここに表示されます。")
                }
            } else if let history {
                List(history) { commit in
                    CommitRow(commit: commit)
                }
            } else {
                ProgressView()
            }
        }
        .task(id: state?.changes) {
            history = (try? await sourceControl.log(project)) ?? []
        }
    }

    private var discardShown: Binding<Bool> {
        Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } })
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { sourceControl.lastError != nil }, set: { if !$0 { sourceControl.lastError = nil } })
    }
}

/// A changed file: name, folder and its change letter.
struct ChangeLabel: View {
    let change: FileChange

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text((change.path as NSString).lastPathComponent)
                    .lineLimit(1)
                let folder = (change.path as NSString).deletingLastPathComponent
                if let old = change.oldPath {
                    Text("\(old) から名前を変更")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !folder.isEmpty {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            ChangeBadge(kind: change.kind)
        }
    }
}

/// The letter Xcode shows for a change: A, M, D, R, T, U.
struct ChangeBadge: View {
    let kind: ChangeKind

    var body: some View {
        Text(letter)
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(color)
            .accessibilityLabel(label)
    }

    private var letter: String {
        switch kind {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .typeChanged: "T"
        case .conflicted: "U"
        }
    }

    private var color: Color {
        switch kind {
        case .added: .green
        case .modified, .typeChanged: .orange
        case .deleted, .conflicted: .red
        case .renamed: .blue
        }
    }

    private var label: LocalizedStringKey {
        switch kind {
        case .added: "追加されたファイル"
        case .modified: "変更されたファイル"
        case .deleted: "削除されたファイル"
        case .renamed: "名前が変更されたファイル"
        case .typeChanged: "種類が変更されたファイル"
        case .conflicted: "競合しているファイル"
        }
    }
}

private struct CommitRow: View {
    let commit: Commit

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(commit.summary)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Text(commit.author.name)
                    Text(verbatim: "·")
                    Text(commit.date, format: .relative(presentation: .named))
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(commit.shortID)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The name and email recorded in commits.
struct GitAuthorForm: View {
    @AppStorage(SourceControl.authorNameKey) private var savedName = ""
    @AppStorage(SourceControl.authorEmailKey) private var savedEmail = ""
    @State private var name = ""
    @State private var email = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名前", text: $name)
                        .textContentType(.name)
                    TextField("メールアドレス", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("コミットの作成者として記録されます。あとから「設定」で変更できます。")
                }
            }
            .navigationTitle("作成者")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        savedName = name.trimmingCharacters(in: .whitespaces)
                        savedEmail = email.trimmingCharacters(in: .whitespaces)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                              || !email.contains("@"))
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            name = savedName
            email = savedEmail
        }
    }
}
