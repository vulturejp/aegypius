import Foundation

/// An item of the sidebar: a file, or a folder with children.
struct FileNode: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    /// A folder with a go.mod directly in Documents.
    let isProject: Bool
    var children: [FileNode]?
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

/// The user's files in the app's Documents folder (shown by the Files app as
/// "On My iPad › <app name>"), or in its iCloud Drive folder (see
/// `CloudStorage`): single-file programs (`*.go` at the top) and projects
/// (folders with a go.mod; their `vendor` folder is not listed).
@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var projects: [FileNode] = []
    @Published private(set) var files: [FileNode] = []
    @Published var selection: URL?
    @Published var lastError: String?
    /// Files are being moved into or out of iCloud.
    @Published private(set) var isMoving = false

    @Published private(set) var directory: URL
    /// The folder is the iCloud Drive one.
    var isICloud: Bool { directory != CloudStorage.localDocuments }
    private var cloudSync: CloudSync?

    /// Files the editor can open (text formats).
    static let editableExtensions: Set<String> = ["go", "mod", "sum", "txt", "md", "json", "yaml", "yml", "toml", "csv", "html", "xml", "tmpl"]

    init(directory: URL = CloudStorage.launchDirectory) {
        self.directory = directory.standardizedFileURL
        refresh()
        if files.isEmpty && projects.isEmpty && !CloudStorage.isEnabled {
            selection = try? create(name: "hello", contents: Templates.hello.code)
        } else {
            selection = files.first?.url ?? firstFile(in: projects)
        }
        if CloudStorage.isEnabled {
            Task { await openICloud() }
        }
    }

    // MARK: iCloud

    /// Opens the iCloud folder (the setting is on): at the first launch
    /// after it was found, or when iCloud became available again.
    private func openICloud() async {
        guard let docs = await CloudStorage.resolveDocuments() else {
            if isICloud { return } // the remembered folder is still there
            lastError = String(localized: "iCloud Drive を使えません。iCloud にサインインし、iCloud Drive でこのアプリをオンにしてください。")
            return
        }
        if directory != docs {
            directory = docs
            selection = nil
            refresh()
            selection = files.first?.url ?? firstFile(in: projects)
        }
        startCloudSync()
    }

    private func startCloudSync() {
        guard cloudSync == nil else { return }
        let sync = CloudSync { [weak self] in self?.refresh() }
        sync.start()
        cloudSync = sync
    }

    /// Moves every file into the iCloud Drive folder (on) or back to the
    /// device (off), and keeps the open file selected.
    func setICloud(_ on: Bool) async {
        guard on != isICloud, !isMoving else { return }
        isMoving = true
        defer { isMoving = false }
        let target: URL
        if on {
            guard let docs = await CloudStorage.resolveDocuments() else {
                lastError = String(localized: "iCloud Drive を使えません。iCloud にサインインし、iCloud Drive でこのアプリをオンにしてください。")
                return
            }
            target = docs
        } else {
            target = CloudStorage.localDocuments
        }
        let from = directory
        let result = await Task.detached(priority: .userInitiated) {
            CloudStorage.moveItems(from: from, to: target, toCloud: on)
        }.value
        let old = selection
        cloudSync?.stop()
        cloudSync = nil
        UserDefaults.standard.set(on, forKey: CloudStorage.enabledKey)
        directory = target
        refresh()
        if on { startCloudSync() }
        if let old, let (src, dest) = result.moved.first(where: { old == $0.key || old.path.hasPrefix($0.key.path + "/") }) {
            selection = URL(fileURLWithPath: dest.path + old.path.dropFirst(src.path.count)).standardizedFileURL
        } else {
            selection = files.first?.url ?? firstFile(in: projects)
        }
        if !result.errors.isEmpty {
            lastError = String(localized: "移動できなかった項目があります:") + "\n" + result.errors.joined(separator: "\n")
        }
    }

    // MARK: Listing

    func refresh() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var ps: [FileNode] = []
        var fs: [FileNode] = []
        for url in urls.map(\.standardizedFileURL) {
            if isDirectory(url) {
                if fm.fileExists(atPath: url.appendingPathComponent("go.mod").path) {
                    ps.append(FileNode(url: url, isDirectory: true, isProject: true, children: children(of: url)))
                }
            } else if url.pathExtension == "go" {
                fs.append(FileNode(url: url, isDirectory: false, isProject: false))
            }
        }
        projects = ps.sorted(by: Self.order)
        files = fs.sorted(by: Self.order)
        if let s = selection, !exists(s) {
            selection = files.first?.url ?? firstFile(in: projects)
        }
    }

    private func children(of dir: URL) -> [FileNode] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var out: [FileNode] = []
        for url in urls.map(\.standardizedFileURL) {
            if isDirectory(url) {
                if url.lastPathComponent == "vendor"
                    && FileManager.default.fileExists(atPath: dir.appendingPathComponent("go.mod").path) {
                    continue // downloaded packages: see the package sheet
                }
                out.append(FileNode(url: url, isDirectory: true, isProject: false, children: children(of: url)))
            } else if Self.editableExtensions.contains(url.pathExtension.lowercased()) {
                out.append(FileNode(url: url, isDirectory: false, isProject: false))
            }
        }
        // Folders first, then go.mod, then the rest by name.
        return out.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            if (a.name == "go.mod") != (b.name == "go.mod") { return a.name == "go.mod" }
            return Self.order(a, b)
        }
    }

    private static func order(_ a: FileNode, _ b: FileNode) -> Bool {
        a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func firstFile(in nodes: [FileNode]) -> URL? {
        for n in nodes {
            if let main = n.children?.first(where: { $0.name == "main.go" }) { return main.url }
            if let f = n.children?.first(where: { !$0.isDirectory }) { return f.url }
        }
        return nil
    }

    /// The project folder that contains url, if any.
    func projectRoot(of url: URL) -> URL? {
        let path = url.standardizedFileURL.path
        return projects.first { path.hasPrefix($0.url.path + "/") }?.url
    }

    // MARK: Creating

    /// Creates `<name>.go` at the top (a single-file program) and selects it.
    @discardableResult
    func create(name: String, contents: String) throws -> URL {
        let url = uniqueURL(in: directory, base: Self.sanitize(name), ext: "go")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        refresh()
        selection = url
        return url
    }

    /// Creates a project folder with go.mod and main.go, and opens main.go.
    func createProject(name: String) {
        let base = Self.sanitize(name)
        let dir = uniqueURL(in: directory, base: base, ext: nil)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Core.newProjectGoMod(dir.lastPathComponent).write(to: dir.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
            let main = dir.appendingPathComponent("main.go")
            try Templates.hello.code.write(to: main, atomically: true, encoding: .utf8)
            refresh()
            selection = main.standardizedFileURL
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Creates a file in a project folder. A name without extension gets
    /// ".go" and a package clause (main at the project root, else the folder name).
    func createFile(in dir: URL, name: String) {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "file" }
        let ext = (base as NSString).pathExtension.isEmpty ? "go" : (base as NSString).pathExtension
        base = Self.sanitize((base as NSString).deletingPathExtension)
        let url = uniqueURL(in: dir, base: base, ext: ext)
        var contents = ""
        if ext == "go" {
            let isRoot = projects.contains { $0.url == dir.standardizedFileURL }
            contents = "package \(isRoot ? "main" : Self.packageName(dir.lastPathComponent))\n\n"
        }
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            refresh()
            selection = url
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Creates a folder (a package of the project) with a first Go file.
    func createFolder(in dir: URL, name: String) {
        let folder = uniqueURL(in: dir, base: Self.sanitize(name), ext: nil)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let pkg = Self.packageName(folder.lastPathComponent)
            let file = folder.appendingPathComponent(pkg).appendingPathExtension("go")
            try "package \(pkg)\n\n".write(to: file, atomically: true, encoding: .utf8)
            refresh()
            selection = file.standardizedFileURL
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func uniqueURL(in dir: URL, base: String, ext: String?) -> URL {
        func make(_ name: String) -> URL {
            let u = dir.appendingPathComponent(name)
            return (ext.map { u.appendingPathExtension($0) } ?? u).standardizedFileURL
        }
        var url = make(base)
        var n = 2
        while exists(url) {
            url = make("\(base) \(n)")
            n += 1
        }
        return url
    }

    // MARK: Changing

    /// Renames a file or folder. A single-file program keeps ".go"; other
    /// files keep their extension unless a new one is given.
    func rename(_ url: URL, to name: String) {
        var newName = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !newName.isEmpty else { return }
        if !isDirectory(url) && (newName as NSString).pathExtension.isEmpty && !url.pathExtension.isEmpty {
            newName += "." + url.pathExtension
        }
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName).standardizedFileURL
        guard dest != url else { return }
        guard !exists(dest) else {
            lastError = String(localized: "同じ名前の項目があります: \(newName)")
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: dest)
            if let s = selection, s == url || s.path.hasPrefix(url.path + "/") {
                selection = URL(fileURLWithPath: dest.path + s.path.dropFirst(url.path.count))
            }
            refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func duplicate(_ url: URL) {
        do {
            let dest = uniqueURL(in: url.deletingLastPathComponent(),
                                 base: url.deletingPathExtension().lastPathComponent + " " + String(localized: "コピー"),
                                 ext: url.pathExtension.isEmpty ? nil : url.pathExtension)
            try FileManager.default.copyItem(at: url, to: dest)
            refresh()
            selection = dest
        } catch {
            lastError = error.localizedDescription
        }
    }

    func delete(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    /// File names: path separators and leading dots are removed.
    static func sanitize(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasSuffix(".go") { s = String(s.dropLast(3)) }
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while s.hasPrefix(".") { s.removeFirst() }
        return s.isEmpty ? String(localized: "名称未設定") : s
    }

    /// A Go package name for a folder name (lowercase letters, digits, _).
    static func packageName(_ folder: String) -> String {
        let s = folder.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        guard let first = s.first, first.isLetter else { return "pkg" + s }
        return s
    }
}
