import AppIntents
import Foundation
import Playground

// Shortcuts actions: run a saved program (a single-file program or a
// project) or a piece of Go code given by the shortcut, and return what it
// printed. They run in the app's process without opening it (the Go core
// runs one program at a time: an action waits while one runs in the app).

/// A program in the workspace: a top-level .go file or a project folder.
struct GoProgramEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Go のプログラム"
    static let defaultQuery = GoProgramQuery()

    /// Path relative to the workspace folder ("hello.go", "myapp").
    let id: String
    let isProject: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id)",
                              subtitle: isProject ? "プロジェクト" : "ファイル",
                              image: .init(systemName: isProject ? "folder" : "doc.text"))
    }

    var url: URL { IntentWorkspace.directory.appendingPathComponent(id) }
}

struct GoProgramQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [GoProgramEntity] {
        let all = IntentWorkspace.programs()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func suggestedEntities() async throws -> [GoProgramEntity] {
        IntentWorkspace.programs()
    }

    func entities(matching string: String) async throws -> [GoProgramEntity] {
        IntentWorkspace.programs().filter { $0.id.localizedCaseInsensitiveContains(string) }
    }
}

/// The workspace folder and its programs, read without the UI.
enum IntentWorkspace {
    static var directory: URL { CloudStorage.launchDirectory }

    static func programs() -> [GoProgramEntity] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                options: [.skipsHiddenFiles])) ?? []
        var out: [GoProgramEntity] = []
        for url in urls {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir, fm.fileExists(atPath: url.appendingPathComponent("go.mod").path) {
                out.append(GoProgramEntity(id: url.lastPathComponent, isProject: true))
            } else if !isDir, url.pathExtension == "go" {
                out.append(GoProgramEntity(id: url.lastPathComponent, isProject: false))
            }
        }
        return out.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Runs a program the way the app does (time limit from the run
    /// settings; working directory: the project, or the workspace folder).
    static func run(code: String?, project: URL?, input: String, args: String) async -> (output: String, status: String) {
        let modules = CloudStorage.localDocuments.appendingPathComponent("Modules", isDirectory: true)
        let d = UserDefaults.standard
        let limit = d.object(forKey: "timeLimitSeconds") == nil ? 5 : d.integer(forKey: "timeLimitSeconds")
        let workDir = project ?? directory
        return await Task.detached(priority: .userInitiated) {
            PlaygroundSetModulesDir(modules.path)
            let opts = PlaygroundNewRunOptions()
            opts?.timeLimitSeconds = limit
            opts?.args = args
            opts?.workDir = workDir.path
            opts?.input = input
            opts?.interactive = false
            let result = project.map { PlaygroundExecuteProject($0.path, opts, nil) }
                ?? PlaygroundExecuteWith(code ?? "", opts, nil)
            return (result?.output ?? "", result?.status ?? "error")
        }.value
    }
}

enum GoIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notFound(String)
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notFound(let name): "\(name) が見つかりません"
        case .failed(let output): "\(output)"
        }
    }
}

/// Text that the run returns: the output, without the status line of a
/// successful run.
private func resultText(_ output: String) -> String {
    output.hasSuffix("\n") ? String(output.dropLast()) : output
}

struct RunGoProgramIntent: AppIntent {
    static let title: LocalizedStringResource = "Go のプログラムを実行"
    static let description = IntentDescription("保存してあるプログラムかプロジェクトを実行し、出力を返します。ビルドエラーやパニックのときは、エラーで停止します。")

    @Parameter(title: "プログラム")
    var program: GoProgramEntity

    @Parameter(title: "標準入力", default: "", inputOptions: String.IntentInputOptions(multiline: true))
    var input: String

    @Parameter(title: "引数", default: "")
    var arguments: String

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$program) を実行") {
            \.$input
            \.$arguments
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let url = program.url
        guard FileManager.default.fileExists(atPath: url.path) else { throw GoIntentError.notFound(program.id) }
        let (output, status): (String, String)
        if program.isProject {
            (output, status) = await IntentWorkspace.run(code: nil, project: url, input: input, args: arguments)
        } else {
            let code = try String(contentsOf: url, encoding: .utf8)
            (output, status) = await IntentWorkspace.run(code: code, project: nil, input: input, args: arguments)
        }
        if status == "error" || status == "panic" { throw GoIntentError.failed(resultText(output)) }
        let text = resultText(output)
        return .result(value: text, dialog: "\(text)")
    }
}

struct RunGoCodeIntent: AppIntent {
    static let title: LocalizedStringResource = "Go のコードを実行"
    static let description = IntentDescription("Go のコード（package main）を実行し、出力を返します。ビルドエラーやパニックのときは、エラーで停止します。")

    @Parameter(title: "コード", inputOptions: String.IntentInputOptions(multiline: true))
    var code: String

    @Parameter(title: "標準入力", default: "", inputOptions: String.IntentInputOptions(multiline: true))
    var input: String

    @Parameter(title: "引数", default: "")
    var arguments: String

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$code) を実行") {
            \.$input
            \.$arguments
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (output, status) = await IntentWorkspace.run(code: code, project: nil, input: input, args: arguments)
        if status == "error" || status == "panic" { throw GoIntentError.failed(resultText(output)) }
        return .result(value: resultText(output))
    }
}

struct GoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RunGoProgramIntent(),
                    phrases: ["\(.applicationName) でプログラムを実行", "\(.applicationName) で \(\.$program) を実行"],
                    shortTitle: "プログラムを実行",
                    systemImageName: "play.fill")
    }
}
