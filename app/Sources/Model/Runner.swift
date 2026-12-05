import Foundation
// gomobile's generated types are not marked Sendable; the core is safe to
// call from any thread.
@preconcurrency import Playground

/// Runs programs through the Go core on a background thread and publishes
/// their streamed output. Only one program runs at a time.
@MainActor
final class Runner: ObservableObject {
    enum Status: String {
        case ok, error, panic, timeout, stopped
        case outputLimit = "output-limit"
        case testFailed = "test-failed"
    }

    enum State: Equatable {
        case idle
        case running
        case finished(Status)
    }

    @Published private(set) var output = ""
    @Published private(set) var state: State = .idle
    /// Error position reported by the last run (panic or build error).
    @Published private(set) var errorDiagnostic: Diagnostic?
    @Published private(set) var duration: TimeInterval = 0
    /// The file the current/last output belongs to.
    @Published private(set) var sourceURL: URL?
    /// The running program is blocked reading standard input.
    @Published private(set) var isWaitingForInput = false
    /// The running program listens for connections at this URL
    /// (http://localhost:<port>), e.g. an HTTP server.
    @Published private(set) var listeningURL: URL?

    var isRunning: Bool { state == .running }
    /// The current/last run is go test.
    @Published private(set) var isTestRun = false
    /// The current run has no time limit.
    @Published private(set) var isUnlimited = false
    private var generation = 0

    /// Runs `code` on the device. Standard input is interactive (see
    /// `sendInput`); relative paths resolve in `workDir`.
    /// Runs `code` (a single-file program), or the whole project when
    /// `project` is set (then `code` is ignored and errors name project files).
    /// With `test`, runs the tests instead (go test -v): of the single-file
    /// program, or of the package of `testPackage` (relative folder) in the
    /// project.
    func run(_ code: String, from url: URL, project: URL? = nil, test: Bool = false, testPackage: String = ".",
             args: String, timeLimitSeconds: Int, workDir: URL,
             onFinish: (() -> Void)? = nil) {
        guard !isRunning else { return }
        isTestRun = test
        isUnlimited = timeLimitSeconds == 0
        generation += 1
        let gen = generation
        output = ""
        errorDiagnostic = nil
        sourceURL = url
        isWaitingForInput = false
        listeningURL = nil
        state = .running
        let start = Date()
        let sink = Sink(write: { [weak self] text in
            Task { @MainActor in
                guard let self, self.generation == gen, self.isRunning else { return }
                self.output += text
            }
        }, waiting: { [weak self] waiting in
            Task { @MainActor in
                guard let self, self.generation == gen, self.isRunning else { return }
                self.isWaitingForInput = waiting
            }
        }, listening: { [weak self] url in
            Task { @MainActor in
                guard let self, self.generation == gen, self.isRunning else { return }
                self.listeningURL = url.isEmpty ? nil : URL(string: url)
            }
        })
        let opts = PlaygroundNewRunOptions()
        opts?.timeLimitSeconds = timeLimitSeconds
        opts?.args = args
        opts?.workDir = workDir.path
        opts?.interactive = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = test
                ? (project.map { PlaygroundTestProject($0.path, testPackage, opts, sink) } ?? PlaygroundTestFile(code, opts, sink))
                : (project.map { PlaygroundExecuteProject($0.path, opts, sink) } ?? PlaygroundExecuteWith(code, opts, sink))
            let file = result?.errorFile ?? ""
            let output = result?.output ?? ""
            let status = Status(rawValue: result?.status ?? "") ?? .error
            let line = result?.errorLine ?? 0
            let col = result?.errorColumn ?? 0
            let message = result?.errorMessage ?? ""
            Task { @MainActor in
                guard self.generation == gen else { return }
                self.output = output
                self.duration = Date().timeIntervalSince(start)
                if line > 0 {
                    self.errorDiagnostic = Diagnostic(file: file.isEmpty || file == "prog.go" ? nil : file,
                                                      line: line, col: col, msg: message,
                                                      severity: status == .panic || status == .testFailed ? .runtime : .error)
                }
                self.isWaitingForInput = false
                self.listeningURL = nil
                self.state = .finished(status)
                onFinish?()
            }
        }
    }

    /// Sends one line to the program's standard input (echoed to the console).
    func sendInput(_ line: String) {
        guard isRunning else { return }
        _ = PlaygroundSendInput(line + "\n")
    }

    /// End of input, like Ctrl-D.
    func closeInput() {
        PlaygroundCloseInput()
    }

    /// Shows build errors found before running, without executing.
    func showBuildErrors(_ diagnostics: [Diagnostic], from url: URL, fileLabel: String? = nil) {
        guard !isRunning else { return }
        generation += 1
        isTestRun = false
        sourceURL = url
        errorDiagnostic = diagnostics.first
        duration = 0
        let name = fileLabel ?? url.lastPathComponent
        output = diagnostics.map { "\($0.file ?? name):\($0.line):\($0.col): \($0.msg)" }.joined(separator: "\n")
            + "\n\nGo build failed.\n"
        state = .finished(.error)
    }

    func stop() {
        PlaygroundStop()
    }

    func clear() {
        guard !isRunning else { return }
        generation += 1
        output = ""
        errorDiagnostic = nil
        state = .idle
    }
}

/// Receives streamed output and input-wait changes from Go, on a Go thread.
/// Its closures are set once and only start main-actor tasks, so it may be
/// used from Go's threads.
private final class Sink: NSObject, PlaygroundOutputSinkProtocol, @unchecked Sendable {
    let onWrite: (String) -> Void
    let onWaiting: (Bool) -> Void
    let onListening: (String) -> Void
    init(write: @escaping (String) -> Void, waiting: @escaping (Bool) -> Void,
         listening: @escaping (String) -> Void) {
        onWrite = write
        onWaiting = waiting
        onListening = listening
    }
    func write(_ text: String?) {
        if let text { onWrite(text) }
    }
    func inputWaiting(_ waiting: Bool) {
        onWaiting(waiting)
    }
    func listening(_ url: String?) {
        onListening(url ?? "")
    }
}
