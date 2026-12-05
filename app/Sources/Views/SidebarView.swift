import SwiftUI

struct SidebarView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var sourceControl: SourceControl
    @State private var prompt: Prompt?
    @State private var promptText = ""
    @State private var deleting: FileNode?
    @State private var showClone = false
    /// Expanded folders, kept across launches.
    @AppStorage("expandedFolders") private var expandedStore = ""

    /// A request for a name.
    enum Prompt: Identifiable {
        case newProject
        case newSingleFile
        case newFile(URL)
        case newFolder(URL)
        case rename(URL)

        var id: String {
            switch self {
            case .newProject: return "project"
            case .newSingleFile: return "single"
            case .newFile(let u): return "file:" + u.path
            case .newFolder(let u): return "folder:" + u.path
            case .rename(let u): return "rename:" + u.path
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .newProject: return "新規プロジェクト"
            case .newSingleFile, .newFile: return "新規ファイル"
            case .newFolder: return "新規フォルダ（パッケージ）"
            case .rename: return "名前を変更"
            }
        }

        var message: LocalizedStringKey {
            switch self {
            case .newProject: return "go.mod と main.go を含むフォルダを作ります。名前はモジュール名にもなります。"
            case .newSingleFile: return "1ファイルで動くプログラムを作ります。"
            case .newFile: return "拡張子を省略すると .go になり、package 行が入ります。"
            case .newFolder: return "フォルダはプロジェクトのパッケージになります（import \"モジュール名/フォルダ名\"）。"
            case .rename: return ""
            }
        }
    }

    var body: some View {
        list
            .listStyle(.sidebar)
            .navigationTitle("")
            // No empty large-title area above the list (iPhone).
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .refreshable { workspace.refresh() }
            .onChange(of: workspace.selection) { _, url in expandParents(of: url) }
            .alert(prompt?.title ?? "", isPresented: promptShown, presenting: prompt) { p in
                TextField("名前", text: $promptText)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("キャンセル", role: .cancel) { prompt = nil }
                Button("OK") { commit(p) }
            } message: { p in
                Text(p.message)
            }
            .sheet(isPresented: $showClone) {
                CloneRepositoryView(workspace: workspace, sourceControl: sourceControl)
            }
            #if DEBUG
            .onAppear {
                // UI-test hook: `-clone <url>` opens the clone sheet.
                if ProcessInfo.processInfo.arguments.contains("-clone") { showClone = true }
            }
            #endif
            .confirmationDialog(deleteTitle, isPresented: deleteShown, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    if let node = deleting { workspace.delete(node.url) }
                    deleting = nil
                }
            } message: {
                Text(deleteMessage)
            }
    }

    private var list: some View {
        List(selection: $workspace.selection) {
            if !workspace.projects.isEmpty {
                Section("プロジェクト") {
                    ForEach(workspace.projects) { node in
                        tree(node)
                    }
                }
            }
            if !workspace.files.isEmpty {
                Section("ファイル") {
                    ForEach(workspace.files) { node in
                        row(node)
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                newMenu
            } label: {
                Label("新規", systemImage: "doc.badge.plus")
            }
            .keyboardShortcut("n", modifiers: .command)
        }
    }

    /// The "+" menu: inside a project, a file or a folder next to the selected
    /// file; otherwise a project, a single file, or a template.
    @ViewBuilder
    private var newMenu: some View {
        if let dir = selectedProjectFolder {
            Button("新規ファイル…", systemImage: "doc.badge.plus") { ask(.newFile(dir), "") }
            Button("新規フォルダ（パッケージ）…", systemImage: "folder.badge.plus") { ask(.newFolder(dir), "") }
        } else {
            Section {
                Button("新規プロジェクト…", systemImage: "folder.badge.plus") { ask(.newProject, "myapp") }
                Button("新規ファイル…", systemImage: "doc.badge.plus") { ask(.newSingleFile, "main") }
            }
            Section("テンプレート") {
                ForEach(Templates.all, id: \.fileName) { t in
                    Button(t.title) {
                        _ = try? workspace.create(name: t.fileName, contents: t.code)
                    }
                }
            }
        }
        Section {
            Button("リポジトリを複製…", systemImage: "square.and.arrow.down.on.square") { showClone = true }
        }
    }

    /// The folder of the selected file when it belongs to a project.
    private var selectedProjectFolder: URL? {
        guard let url = workspace.selection, workspace.projectRoot(of: url) != nil else { return nil }
        return url.deletingLastPathComponent().standardizedFileURL
    }

    // MARK: Rows

    private var expanded: Set<String> {
        get { Set(expandedStore.split(separator: "\n").map(String.init)) }
        nonmutating set { expandedStore = newValue.sorted().joined(separator: "\n") }
    }

    private func isExpanded(_ url: URL) -> Binding<Bool> {
        Binding(get: { expanded.contains(url.path) },
                set: { open in
                    var s = expanded
                    if open { s.insert(url.path) } else { s.remove(url.path) }
                    expanded = s
                })
    }

    /// Expands the folders of the selected file so it is visible.
    private func expandParents(of url: URL?) {
        guard let url else { return }
        var dir = url.deletingLastPathComponent().standardizedFileURL
        var set = expanded
        while dir.path.hasPrefix(workspace.directory.path + "/") {
            set.insert(dir.path)
            dir = dir.deletingLastPathComponent().standardizedFileURL
        }
        if set != expanded { expanded = set }
    }

    private func tree(_ node: FileNode) -> AnyView {
        guard node.isDirectory else { return AnyView(row(node)) }
        return AnyView(
            DisclosureGroup(isExpanded: isExpanded(node.url)) {
                ForEach(node.children ?? []) { child in
                    tree(child)
                }
            } label: {
                label(node)
                    .contextMenu { folderMenu(node) }
            }
        )
    }

    private func row(_ node: FileNode) -> some View {
        label(node)
            .tag(node.url)
            .contextMenu {
                Button("名前を変更", systemImage: "pencil") { ask(.rename(node.url), node.name) }
                Button("複製", systemImage: "plus.square.on.square") { workspace.duplicate(node.url) }
                Divider()
                Button("削除", systemImage: "trash", role: .destructive) { deleting = node }
            }
            .swipeActions {
                Button("削除", systemImage: "trash", role: .destructive) { deleting = node }
            }
    }

    @ViewBuilder
    private func folderMenu(_ node: FileNode) -> some View {
        if node.isProject {
            Button("ソース管理…", systemImage: "arrow.triangle.branch") {
                sourceControl.presentedProject = node.url
            }
            Divider()
        }
        Button("新規ファイル…", systemImage: "doc.badge.plus") { ask(.newFile(node.url), "") }
        Button("新規フォルダ（パッケージ）…", systemImage: "folder.badge.plus") { ask(.newFolder(node.url), "") }
        Divider()
        Button("名前を変更", systemImage: "pencil") { ask(.rename(node.url), node.name) }
        Button("削除", systemImage: "trash", role: .destructive) { deleting = node }
    }

    private func label(_ node: FileNode) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(node.name).lineLimit(1)
                Spacer(minLength: 0)
                if node.isProject, let branch = sourceControl.states[node.url]?.branch {
                    // The project is under source control: its branch.
                    Text(branch)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !node.isDirectory, let change = sourceControl.change(of: node.url) {
                    ChangeBadge(kind: change.kind)
                }
            }
        } icon: {
            Image(systemName: icon(node))
        }
    }

    private func icon(_ node: FileNode) -> String {
        if node.isProject { return "folder.badge.gearshape" }
        if node.isDirectory { return "folder" }
        switch node.url.pathExtension {
        case "go": return "chevron.left.forwardslash.chevron.right"
        case "mod", "sum": return "gearshape"
        default: return "doc.text"
        }
    }

    // MARK: Prompts and deletion

    private var promptShown: Binding<Bool> {
        Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })
    }

    private var deleteShown: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var deleteTitle: LocalizedStringKey {
        deleting?.isDirectory == true ? "このフォルダを削除しますか？" : "このファイルを削除しますか？"
    }

    private var deleteMessage: String {
        guard let node = deleting else { return "" }
        return node.isDirectory ? String(localized: "\(node.name)（中のファイルもすべて削除されます）") : node.name
    }

    private func ask(_ p: Prompt, _ initial: String) {
        promptText = initial
        prompt = p
    }

    private func commit(_ p: Prompt) {
        let name = promptText
        prompt = nil
        switch p {
        case .newProject:
            workspace.createProject(name: name)
        case .newSingleFile:
            do {
                try workspace.create(name: name, contents: Templates.empty.code)
            } catch {
                workspace.lastError = error.localizedDescription
            }
        case .newFile(let dir):
            workspace.createFile(in: dir, name: name)
        case .newFolder(let dir):
            workspace.createFolder(in: dir, name: name)
        case .rename(let url):
            workspace.rename(url, to: name)
        }
    }
}
