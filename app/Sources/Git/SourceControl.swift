import Foundation
import GitKit

/// Git for projects (folders with a go.mod); single-file programs have none.
///
/// The working tree is the project folder, which may be in iCloud Drive;
/// its git directory stays on the device in Application Support/Git (see
/// `GitDirectories`), so iCloud never syncs git's index and refs.

/// The git state of one project that has a repository.
struct ProjectGitState: Equatable {
    var branch: String?
    var changes: [FileChange]
    /// The URL of "origin", nil without a remote.
    var remoteURL: String?
    /// Against the remote branch, as last fetched (nil when HEAD is detached).
    var sync: SyncStatus?
}

/// Push or pull, the two operations that use the network (only when the
/// user taps them).
enum RemoteAction: Sendable {
    case push, pull
}

/// Where each project's git directory is: Application Support/Git/<project>.git.
/// The key is the project folder's name (unique in the workspace), so it
/// stays the same when the files move into or out of iCloud Drive.
enum GitDirectories {
    static let root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Git", isDirectory: true)

    static func url(forProject project: URL) -> URL {
        root.appendingPathComponent(project.lastPathComponent + ".git", isDirectory: true)
    }

    static func exists(forProject project: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(forProject: project).appendingPathComponent("HEAD").path)
    }

    /// The project folder was renamed: its repository goes with it.
    static func move(from old: URL, to new: URL) {
        let from = url(forProject: old)
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        try? FileManager.default.moveItem(at: from, to: url(forProject: new))
    }

    /// The project folder was deleted.
    static func remove(forProject project: URL) {
        try? FileManager.default.removeItem(at: url(forProject: project))
    }

    /// Files git must never see, kept in the git directory's info/exclude
    /// (nothing is written into the project): iCloud Drive's placeholders of
    /// files not downloaded yet (".main.go.icloud") and Finder's files.
    static func excludeSystemFiles(in gitDirectory: URL) {
        let info = gitDirectory.appendingPathComponent("info", isDirectory: true)
        let file = info.appendingPathComponent("exclude")
        let marker = "# Aegypius"
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !existing.contains(marker) else { return }
        try? FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        let lines = "\(marker): iCloud Drive placeholders and Finder files are not project files.\n.*.icloud\n.DS_Store\n"
        try? (existing + (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + lines)
            .write(to: file, atomically: true, encoding: .utf8)
    }
}

/// Runs git off the main thread, one operation at a time.
actor GitWorker {
    private var repositories: [URL: Repository] = [:]

    private func repository(_ project: URL) throws -> Repository? {
        if let r = repositories[project] { return r }
        guard GitDirectories.exists(forProject: project) else { return nil }
        GitDirectories.excludeSystemFiles(in: GitDirectories.url(forProject: project))
        let r = try Repository.open(gitDirectory: GitDirectories.url(forProject: project), workTree: project)
        repositories[project] = r
        return r
    }

    private func existing(_ project: URL) throws -> Repository {
        guard let r = try repository(project) else {
            throw GitError(code: GitError.notFoundCode, message: String(localized: "このプロジェクトにはリポジトリがありません"))
        }
        return r
    }

    /// nil when the project has no repository.
    func state(of project: URL) throws -> ProjectGitState? {
        guard let r = try repository(project) else { return nil }
        return ProjectGitState(branch: try r.currentBranch(), changes: try r.status(),
                               remoteURL: r.remoteURL(), sync: try r.syncStatus())
    }

    func setRemote(_ project: URL, url: String) throws {
        try existing(project).setRemote(url: url)
    }

    func push(_ project: URL, credentials: Credentials?) throws {
        try existing(project).push(credentials: credentials)
    }

    func pull(_ project: URL, credentials: Credentials?, author: Signature) throws -> PullResult {
        try existing(project).pull(credentials: credentials, author: author)
    }

    func create(_ project: URL) throws {
        let dir = GitDirectories.url(forProject: project)
        try FileManager.default.createDirectory(at: GitDirectories.root, withIntermediateDirectories: true)
        let r = try Repository.create(gitDirectory: dir, workTree: project)
        GitDirectories.excludeSystemFiles(in: dir)
        repositories[project] = r
    }

    func commit(_ project: URL, changes: [FileChange], message: String, author: Signature) throws {
        try existing(project).commit(changes, message: message, author: author)
    }

    func diff(_ project: URL, change: FileChange) throws -> FileDiff {
        try existing(project).diff(change)
    }

    func log(_ project: URL) throws -> [Commit] {
        try existing(project).log()
    }

    func discard(_ project: URL, change: FileChange) throws {
        try existing(project).discard(change)
    }

    /// Closes repositories whose project moved, was renamed or deleted.
    func forget(except projects: Set<URL>) {
        repositories = repositories.filter { projects.contains($0.key) }
    }
}

/// The git state the views show, for every project with a repository.
@MainActor
final class SourceControl: ObservableObject {
    /// Projects with a repository and their state.
    @Published private(set) var states: [URL: ProjectGitState] = [:]
    /// The project whose Source Control sheet is shown.
    @Published var presentedProject: URL?
    @Published var lastError: String?
    /// The push or pull running for a project.
    @Published private(set) var syncing: [URL: RemoteAction] = [:]
    /// What the last push or pull of a project did ("プッシュしました").
    @Published private(set) var syncResult: [URL: String] = [:]
    /// The remote asked for credentials (none saved, or refused).
    @Published var credentialRequest: CredentialRequest?
    /// The git operation running. Git writes the project's files and reads
    /// all of them, so meanwhile nothing else may touch them: the editor,
    /// running and the sidebar are locked (see `FileTransfer`).
    @Published private(set) var activity: GitActivity?
    /// Items of a project still downloading from iCloud Drive (set by the
    /// workspace's owner); git waits for them.
    var pendingDownloads: (URL) -> Int = { _ in 0 }

    struct GitActivity: Equatable {
        enum Kind: Equatable {
            case waitingForICloud, creating, committing, discarding, pulling, pushing, cloning
        }
        let kind: Kind
    }

    struct CredentialRequest: Identifiable {
        let id = UUID()
        let project: URL
        let host: String
        let action: RemoteAction
        /// Saved or entered credentials were refused.
        let refused: Bool
    }

    let worker = GitWorker()
    private var projects: [URL] = []
    private var refreshTask: Task<Void, Never>?
    private var saveObserver: NSObjectProtocol?

    /// The commit author, asked for before the first commit.
    static let authorNameKey = "gitAuthorName"
    static let authorEmailKey = "gitAuthorEmail"
    /// Commit as the signed-in GitHub account (on unless turned off in Accounts).
    static let useGitHubAuthorKey = "gitUseGitHubAuthor"

    /// The commit author: the GitHub account when signed in (its user ID,
    /// and its no-reply address, by which GitHub links commits to the
    /// account), else the name and email entered in Accounts.
    static var author: Signature? {
        let d = UserDefaults.standard
        if d.object(forKey: useGitHubAuthorKey) as? Bool ?? true, let account = GitHubAccount.current {
            return Signature(name: account.login, email: account.commitEmail)
        }
        guard let name = d.string(forKey: authorNameKey), !name.isEmpty,
              let email = d.string(forKey: authorEmailKey), !email.isEmpty else { return nil }
        return Signature(name: name, email: email)
    }

    init() {
        #if DEBUG
        // UI-test hook: `-gitbusy` shows a running pull.
        if ProcessInfo.processInfo.arguments.contains("-gitbusy") { activity = GitActivity(kind: .pulling) }
        #endif
        // Saving a file changes its project's status (the badges).
        saveObserver = NotificationCenter.default.addObserver(forName: SourceDocument.didSave, object: nil,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// The projects of the workspace changed (listing, rename, iCloud move).
    func update(projects: [URL]) {
        guard projects != self.projects else { return }
        self.projects = projects
        refresh(delay: 0)
    }

    /// Reads the status of every project (shortly, after a burst of saves).
    func refresh(delay: Double = 0.3) {
        refreshTask?.cancel()
        let projects = projects
        refreshTask = Task { [weak self, worker] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await worker.forget(except: Set(projects))
            var states: [URL: ProjectGitState] = [:]
            for p in projects {
                if let s = try? await worker.state(of: p) { states[p] = s }
            }
            guard !Task.isCancelled, let self else { return }
            if self.states != states { self.states = states }
        }
    }

    func hasRepository(_ project: URL) -> Bool { states[project] != nil }

    /// The change of a file, for its badge in the sidebar.
    func change(of url: URL) -> FileChange? {
        let path = url.standardizedFileURL.path
        guard let (project, state) = states.first(where: { path.hasPrefix($0.key.path + "/") }) else { return nil }
        let relative = String(path.dropFirst(project.path.count + 1))
        return state.changes.first { $0.path == relative }
    }

    // MARK: Actions

    func createRepository(_ project: URL) async {
        await run { try await self.exclusive(.creating, project: project) { try await self.worker.create(project) } }
        refresh(delay: 0)
    }

    /// Returns false when it failed (the error is in `lastError`).
    func commit(_ project: URL, changes: [FileChange], message: String) async -> Bool {
        guard let author = Self.author else { return false }
        let ok = await run {
            try await self.exclusive(.committing, project: project) {
                try await self.worker.commit(project, changes: changes, message: message, author: author)
            }
        }
        refresh(delay: 0)
        return ok
    }

    func discard(_ project: URL, change: FileChange) async {
        await run {
            try await self.exclusive(.discarding, project: project) {
                try await self.worker.discard(project, change: change)
            }
        }
        refresh(delay: 0)
    }

    /// Runs one git operation at a time, after the project's iCloud
    /// downloads (git would see missing files), with the app locked.
    func exclusive<T>(_ kind: GitActivity.Kind, project: URL?,
                      _ work: () async throws -> T) async throws -> T {
        guard activity == nil else {
            throw GitError(code: -1, message: String(localized: "ほかの Git の操作が終わるまで待ってください。"))
        }
        defer { activity = nil }
        if let project, pendingDownloads(project) > 0 {
            activity = GitActivity(kind: .waitingForICloud)
            let deadline = Date().addingTimeInterval(300)
            while pendingDownloads(project) > 0 {
                guard Date() < deadline else {
                    throw GitError(code: -1, message: String(
                        localized: "iCloud Drive からファイルをダウンロードできませんでした。ネットワークを確認して、もう一度試してください。"))
                }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        activity = GitActivity(kind: kind)
        return try await work()
    }

    /// Adds the remote "origin", or changes its URL.
    func setRemote(_ project: URL, url: String) async -> Bool {
        let ok = await run { try await self.worker.setRemote(project, url: url) }
        refresh(delay: 0)
        return ok
    }

    /// Pushes or pulls the project's current branch. Uses the credentials
    /// saved for the remote's host (or `credentials`, saved when `save`);
    /// asks for them when the remote wants some. Returns true when files may
    /// have changed (a pull).
    @discardableResult
    func perform(_ action: RemoteAction, project: URL, credentials entered: Credentials? = nil,
                 save: Bool = false) async -> Bool {
        guard syncing[project] == nil else { return false }
        let host = CredentialStore.host(of: states[project]?.remoteURL)
        let credentials = entered ?? host.flatMap(CredentialStore.load)
        syncing[project] = action
        syncResult[project] = nil
        defer {
            syncing[project] = nil
            refresh(delay: 0)
        }
        do {
            switch action {
            case .push:
                try await exclusive(.pushing, project: project) {
                    try await worker.push(project, credentials: credentials)
                }
                syncResult[project] = String(localized: "プッシュしました")
            case .pull:
                let author = Self.author ?? Signature(name: "", email: "")
                let result = try await exclusive(.pulling, project: project) {
                    try await worker.pull(project, credentials: credentials, author: author)
                }
                switch result {
                case .upToDate: syncResult[project] = String(localized: "最新の状態です")
                case .fastForwarded: syncResult[project] = String(localized: "プルしました")
                case .merged: syncResult[project] = String(localized: "プルして、変更をまとめました")
                }
            }
            if save, let entered, let host { CredentialStore.save(entered, host: host) }
            return action == .pull
        } catch let error as GitError where error.isAuthentication && host != nil {
            credentialRequest = CredentialRequest(project: project, host: host!, action: action,
                                                  refused: credentials != nil)
            return false
        } catch let error as GitError where error.httpStatus == 403 {
            // The token is valid but may not do this: say which permission it lacks.
            var message = "サーバーが拒否しました（403）。トークンにこのリポジトリへの書き込み権限があるか確認してください。"
            if host == GitHubAccount.host, let url = states[project]?.remoteURL,
               let reason = await GitHubAccount.explainPushRefusal(remoteURL: url) {
                message = reason
            }
            lastError = message
            return false
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func diff(_ project: URL, change: FileChange) async throws -> FileDiff {
        try await worker.diff(project, change: change)
    }

    func log(_ project: URL) async throws -> [Commit] {
        try await worker.log(project)
    }

    @discardableResult
    private func run(_ work: @escaping () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }
}

// MARK: Cloning

/// Lets the user stop a clone from the main thread while libgit2 runs it.
final class CloneCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

extension SourceControl {
    /// The project folder name for a clone URL: its last path component
    /// without ".git" ("https://github.com/user/repo.git" → "repo").
    nonisolated static func projectName(forCloneURL url: String) -> String? {
        guard let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme?.lowercased() == "https", u.host != nil else { return nil }
        var name = u.lastPathComponent
        if name.lowercased().hasSuffix(".git") { name = String(name.dropLast(4)) }
        name = name.replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty || name == "/" ? nil : name
    }

    /// Clones as an exclusive git operation (the app is locked meanwhile).
    func clone(url: String, into destination: URL, credentials: Credentials?,
               cancellation: CloneCancellation,
               progress: @escaping @Sendable (CloneProgress) -> Void) async throws {
        try await exclusive(.cloning, project: nil) {
            try await Self.clone(url: url, into: destination, credentials: credentials,
                                 cancellation: cancellation, progress: progress)
        }
    }

    /// Clones `url` into `destination` (a new project folder) with its git
    /// directory in Application Support. Only Go projects (a go.mod at the
    /// top) are kept: source control is for projects only.
    nonisolated static func clone(url: String, into destination: URL, credentials: Credentials?,
                                  cancellation: CloneCancellation,
                                  progress: @escaping @Sendable (CloneProgress) -> Void) async throws {
        let gitDirectory = GitDirectories.url(forProject: destination)
        // A repository left by a deleted project of the same name.
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: gitDirectory)
        }
        try await Task.detached(priority: .userInitiated) {
            _ = try Repository.clone(from: url.trimmingCharacters(in: .whitespacesAndNewlines),
                                     gitDirectory: gitDirectory, workTree: destination,
                                     credentials: credentials) { p in
                progress(p)
                return !cancellation.isCancelled
            }
            GitDirectories.excludeSystemFiles(in: gitDirectory)
            guard FileManager.default.fileExists(atPath: destination.appendingPathComponent("go.mod").path) else {
                try? FileManager.default.removeItem(at: destination)
                try? FileManager.default.removeItem(at: gitDirectory)
                throw GitError(code: GitError.notFoundCode, message: String(
                    localized: "このリポジトリには go.mod がありません。複製できるのは Go のプロジェクト（最上位に go.mod があるリポジトリ）だけです。"))
            }
        }.value
    }
}
