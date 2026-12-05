import SwiftUI

/// Sidebar of files + editor, in the layout of Swift Playgrounds.
struct RootView: View {
    @StateObject private var workspace = Workspace()
    @StateObject private var runner = Runner()
    @StateObject private var modules = ModuleManager()
    @StateObject private var sourceControl = SourceControl()
    /// Not observed here: only the Run Settings popover shows the values,
    /// so changing them must not redraw the editor (and its toolbar, which
    /// hosts the popover).
    @State private var settings = RunSettings()
    @State private var document: SourceDocument?
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// iPhone (one column at a time): the column shown.
    @State private var compactColumn: NavigationSplitViewColumn = {
        #if DEBUG
        // UI-test hook: `-sidebar` starts on the file list on iPhone too.
        if ProcessInfo.processInfo.arguments.contains("-sidebar") { return .sidebar }
        #endif
        return .detail
    }()
    /// A line to show in the next opened file (errors in other files).
    @State private var pendingLine: (url: URL, line: Int)?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            SidebarView(workspace: workspace, sourceControl: sourceControl)
                // Its files are moving, or git is working on them.
                .disabled(workspace.moveProgress != nil || sourceControl.activity != nil)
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
                             onSetICloud: { on in Task { await workspace.setICloud(on) } },
                             transfer: FileTransfer(workspace, sourceControl),
                             onShowSourceControl: document.projectRoot.map { root in
                                 { sourceControl.presentedProject = root }
                             })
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
            if args.contains("-noselection") { workspace.selection = nil }
            if let i = args.firstIndex(of: "-open"), i + 1 < args.count {
                workspace.refresh()
                workspace.selection = workspace.directory.appendingPathComponent(args[i + 1]).standardizedFileURL
            }
            if args.contains("-sourcecontrol"), let url = workspace.selection {
                sourceControl.presentedProject = workspace.projectRoot(of: url)
            }
            #endif
        }
        .onChange(of: workspace.selection) { _, url in open(url) }
        .onChange(of: workspace.projects, initial: true) { _, projects in
            sourceControl.update(projects: projects.map(\.url))
        }
        .onChange(of: workspace.pendingDownloads) {
            sourceControl.refresh() // downloaded files change the git status
        }
        .onAppear {
            // The workspace lives as long as the app (no cycle: it does not
            // refer to source control).
            let workspace = workspace
            sourceControl.pendingDownloads = { project in workspace.pendingDownloads(in: project) }
        }
        .sheet(isPresented: Binding(get: { sourceControl.presentedProject != nil },
                                    set: { if !$0 { sourceControl.presentedProject = nil } })) {
            if let project = sourceControl.presentedProject {
                SourceControlView(project: project, sourceControl: sourceControl,
                                  onSave: { document?.save() },
                                  onFilesChanged: {
                                      workspace.refresh()
                                      document?.reloadIfChangedOnDisk()
                                  })
                    .presentationSizing(.page)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background, .inactive:
                document?.save()
            case .active:
                workspace.refreshInBackground()
                sourceControl.refresh(delay: 0)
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

