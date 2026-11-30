import Foundation
import Playground

/// A positioned compiler/runtime message. Lines and columns are 1-based.
struct Diagnostic: Codable, Hashable {
    enum Severity: String, Codable { case error, runtime }
    /// File relative to the project folder; nil means the edited file.
    var file: String?
    var line: Int
    var col: Int
    var msg: String
    var severity: Severity = .error

    enum CodingKeys: String, CodingKey { case file, line, col, msg }
}

/// A project: a folder with a go.mod. `file` paths are relative to `root`.
struct ProjectRef: Hashable {
    var root: URL
    var file: String

    /// The folder of the file relative to the root ("." for the root).
    var packageDir: String {
        let dir = (file as NSString).deletingLastPathComponent
        return dir.isEmpty ? "." : dir
    }
}

struct Completion: Codable, Hashable {
    var label: String
    var insert: String
    var kind: String
    var detail: String?
}

/// Thin Swift wrapper over the gomobile-generated `Playground` API.
/// Every call is synchronous; call `check` off the main thread.
enum Core {
    static func check(_ code: String, project: ProjectRef? = nil) -> [Diagnostic] {
        if let project {
            return decode(PlaygroundCheckProject(project.root.path, project.file, code)) ?? []
        }
        return decode(PlaygroundCheck(code)) ?? []
    }

    static func format(_ code: String) -> String {
        PlaygroundFormat(code)
    }

    /// `prefix` is the current line up to the cursor.
    static func complete(code: String, prefix: String, project: ProjectRef? = nil) -> [Completion] {
        if let project {
            return decode(PlaygroundCompleteProject(project.root.path, project.file, code, prefix)) ?? []
        }
        return decode(PlaygroundComplete(code, prefix)) ?? []
    }

    /// Whether a single-file program declares Test/Benchmark/Fuzz functions.
    static func hasTests(_ code: String) -> Bool { PlaygroundHasTests(code) }

    /// Whether the package of a project file (its folder) has _test.go files.
    static func projectHasTests(_ project: ProjectRef) -> Bool {
        PlaygroundProjectHasTests(project.root.path, project.packageDir)
    }

    static func newProjectGoMod(_ name: String) -> String {
        PlaygroundNewProjectGoMod(name)
    }

    // MARK: Modules

    /// Non-standard-library imports of `code` whose source is not downloaded.
    /// `project` is the project folder, or nil for the shared Modules folder.
    static func missingImports(_ code: String, project: URL?) -> [String] {
        decode(PlaygroundMissingProjectImports(project?.path ?? "", code)) ?? []
    }

    static func installedModules(project: URL?) -> [ModuleInfo] {
        decode(PlaygroundProjectModules(project?.path ?? "")) ?? []
    }

    /// Network access. For a project, downloads what all its files import
    /// into its vendor folder; otherwise what `code` imports. Call off the main thread.
    static func fetchImports(of code: String, project: URL?, progress: @escaping (String) -> Void) -> FetchResult {
        let json = project.map { PlaygroundFetchProjectImports($0.path, ProgressSink(progress)) }
            ?? PlaygroundFetchImports(code, ProgressSink(progress))
        return decode(json) ?? FetchResult(error: "invalid response")
    }

    /// Network access. `query` is "path" or "path@version". Call off the main thread.
    static func fetchModule(_ query: String, project: URL?, progress: @escaping (String) -> Void) -> FetchResult {
        decode(PlaygroundFetchProjectModule(project?.path ?? "", query, ProgressSink(progress))) ?? FetchResult(error: "invalid response")
    }

    /// Returns an error message, or nil on success.
    static func removeModule(_ path: String, project: URL?) -> String? {
        let e = PlaygroundRemoveProjectModule(project?.path ?? "", path)
        return e.isEmpty ? nil : e
    }

    private static func decode<T: Decodable>(_ json: String) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}

struct ModuleInfo: Codable, Hashable, Identifiable {
    var path: String
    var version: String
    var id: String { path }
}

struct FetchResult: Codable {
    var installed: [ModuleInfo] = []
    var warnings: [String] = []
    var error: String?
}

private final class ProgressSink: NSObject, PlaygroundProgressProtocol {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
    func update(_ message: String?) {
        if let message { handler(message) }
    }
}
