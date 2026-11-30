import SwiftUI

/// Sidebar of files + editor, in the layout of Swift Playgrounds.
struct RootView: View {
    @StateObject private var workspace = Workspace()
    @StateObject private var runner = Runner()
    @StateObject private var modules = ModuleManager()
    /// Not observed here: only the Run Settings popover shows the values,
    /// so changing them must not redraw the editor (and its toolbar, which
    /// hosts the popover).
    @State private var settings = RunSettings()
    @State private var document: SourceDocument?
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// A line to show in the next opened file (errors in other files).
    @State private var pendingLine: (url: URL, line: Int)?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(workspace: workspace)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            if let document {
                EditorScreen(document: document, runner: runner, modules: modules, settings: settings,
                             workDir: workspace.directory,
                             onRunFinished: { workspace.refresh() },
                             onOpenFile: { url, line in
                                 pendingLine = (url.standardizedFileURL, line)
                                 workspace.selection = url.standardizedFileURL
                             },
                             initialLine: pendingLine?.url == document.url ? pendingLine?.line : nil,
                             isICloud: workspace.isICloud,
                             onSetICloud: { on in Task { await workspace.setICloud(on) } })
                    .id(document.url)
            } else {
                ContentUnavailableView {
                    Label("ファイルがありません", systemImage: "doc.text")
                } description: {
                    Text("サイドバーの ＋ から新しいファイルを作成してください。")
                }
            }
        }
        .onAppear {
            open(workspace.selection)
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-sidebar") { columnVisibility = .all }
            if let i = args.firstIndex(of: "-open"), i + 1 < args.count {
                workspace.refresh()
                workspace.selection = workspace.directory.appendingPathComponent(args[i + 1]).standardizedFileURL
            }
            #endif
        }
        .onChange(of: workspace.selection) { _, url in open(url) }
        .overlay {
            if workspace.isMoving {
                ProgressView("ファイルを移動しています…")
                    .padding(24)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background, .inactive:
                document?.save()
            case .active:
                workspace.refresh()
                document?.reloadIfChangedOnDisk()
            @unknown default:
                break
            }
        }
        .alert("エラー", isPresented: Binding(get: { workspace.lastError != nil }, set: { if !$0 { workspace.lastError = nil } })) {
            Button("OK") { workspace.lastError = nil }
        } message: {
            Text(workspace.lastError ?? "")
        }
    }

    private func open(_ url: URL?) {
        guard document?.url != url else { return }
        if let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return // folders are not opened
        }
        document?.save()
        document = url.map { SourceDocument(url: $0, projectRoot: workspace.projectRoot(of: $0)) }
        if pendingLine?.url != url { pendingLine = nil }
    }
}
