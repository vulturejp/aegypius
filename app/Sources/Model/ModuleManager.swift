import Foundation
import Playground

/// Downloaded third-party modules. Downloading is the app's only network
/// access and happens only when the user taps a download button; running
/// code always works offline from the downloaded source.
@MainActor
final class ModuleManager: ObservableObject {
    @Published private(set) var installed: [ModuleInfo] = []
    @Published private(set) var isFetching = false
    @Published private(set) var progress = ""
    /// Result of the last download, shown until dismissed.
    @Published var lastResult: FetchResult?
    /// Where packages go: the open project's vendor folder, or nil for the
    /// shared Modules folder of single-file programs.
    @Published var project: URL? {
        didSet { if project != oldValue { lastResult = nil; refresh() } }
    }

    /// Documents/Modules: visible (and editable) in the Files app.
    let directory: URL

    init(documents: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
        directory = documents.appendingPathComponent("Modules", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        PlaygroundSetModulesDir(directory.path)
        refresh()
    }

    func refresh() {
        installed = Core.installedModules(project: project)
    }

    func fetchImports(of code: String) async -> FetchResult {
        let project = project
        return await fetch { Core.fetchImports(of: code, project: project, progress: $0) }
    }

    func fetchModule(_ query: String) async -> FetchResult {
        let project = project
        return await fetch { Core.fetchModule(query, project: project, progress: $0) }
    }

    private func fetch(_ work: @escaping (@escaping (String) -> Void) -> FetchResult) async -> FetchResult {
        guard !isFetching else { return FetchResult(error: String(localized: "別のダウンロードを実行中です")) }
        isFetching = true
        progress = String(localized: "準備中…")
        let update: (String) -> Void = { [weak self] msg in
            Task { @MainActor in self?.progress = msg }
        }
        let result = await Task.detached(priority: .userInitiated) { work(update) }.value
        isFetching = false
        progress = ""
        lastResult = result
        refresh()
        return result
    }

    func remove(_ module: ModuleInfo) {
        if let error = Core.removeModule(module.path, project: project) {
            lastResult = FetchResult(error: error)
        }
        refresh()
    }
}
