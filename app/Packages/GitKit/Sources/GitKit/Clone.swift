import Clibgit2
import Foundation

/// A user name and a password (or a personal access token) for HTTPS.
public struct Credentials: Sendable, Equatable {
    public var username: String
    public var password: String
    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// How far a clone has got.
public struct CloneProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Downloading objects.
        case receiving
        /// Resolving deltas of the downloaded objects.
        case resolving
        /// Writing the files of the working tree.
        case checkingOut
    }
    public let phase: Phase
    public let completed: Int
    public let total: Int
    /// Bytes downloaded so far.
    public let receivedBytes: Int
}

/// State shared with libgit2's C callbacks through their payload pointer
/// (clone, fetch and push).
final class TransferContext {
    let gitDirectory: String
    let workTree: String
    let credentials: Credentials?
    let onProgress: (CloneProgress) -> Bool
    var credentialAttempts = 0
    var cancelled = false
    var authenticationFailed = false
    var lastPhase: CloneProgress.Phase?
    var lastReport = Date.distantPast
    /// Why the remote refused a pushed reference ("fetch first", …).
    var pushRejection: String?

    init(gitDirectory: String = "", workTree: String = "", credentials: Credentials?,
         onProgress: @escaping (CloneProgress) -> Bool = { _ in true }) {
        self.gitDirectory = gitDirectory
        self.workTree = workTree
        self.credentials = credentials
        self.onProgress = onProgress
    }

    /// Reports at most ~10 times a second (and at every phase change).
    /// Returns false when the user cancelled.
    func report(_ p: CloneProgress) -> Bool {
        let now = Date()
        if p.phase != lastPhase || p.completed == p.total || now.timeIntervalSince(lastReport) > 0.1 {
            lastPhase = p.phase
            lastReport = now
            if !onProgress(p) { cancelled = true }
        }
        return !cancelled
    }

    static func from(_ payload: UnsafeMutableRawPointer?) -> TransferContext {
        Unmanaged<TransferContext>.fromOpaque(payload!).takeUnretainedValue()
    }

    /// Credentials and download progress for a remote operation.
    func install(on callbacks: inout git_remote_callbacks, payload: UnsafeMutableRawPointer) {
        callbacks.payload = payload
        callbacks.transfer_progress = { stats, payload in
            guard let s = stats?.pointee else { return 0 }
            let ctx = TransferContext.from(payload)
            let resolving = s.received_objects == s.total_objects && s.total_deltas > 0
            let p = resolving
                ? CloneProgress(phase: .resolving, completed: Int(s.indexed_deltas), total: Int(s.total_deltas),
                                receivedBytes: s.received_bytes)
                : CloneProgress(phase: .receiving, completed: Int(s.received_objects), total: Int(s.total_objects),
                                receivedBytes: s.received_bytes)
            return ctx.report(p) ? 0 : GIT_EUSER.rawValue
        }
        callbacks.credentials = { out, _, usernameFromURL, allowed, payload in
            let ctx = TransferContext.from(payload)
            ctx.credentialAttempts += 1
            // No credentials, or the given ones were refused (libgit2 asks again).
            guard let c = ctx.credentials, ctx.credentialAttempts == 1,
                  allowed & GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue != 0 else {
                ctx.authenticationFailed = true
                return GIT_EUSER.rawValue
            }
            let user = c.username.isEmpty ? (usernameFromURL.map { String(cString: $0) } ?? "git") : c.username
            return git_credential_userpass_plaintext_new(out, user, c.password)
        }
    }

    /// The error of a failed remote operation: authentication first, as
    /// libgit2 reports it as a plain user error.
    func error(for code: Int32, _ context: String) -> GitError {
        if authenticationFailed {
            return GitError(code: GIT_EAUTH.rawValue, message: credentials == nil
                            ? "このリポジトリには認証が必要です。ユーザー名とトークンを入力してください。"
                            : "認証に失敗しました。ユーザー名とトークンを確認してください。")
        }
        return GitError.last(code, context)
    }
}

extension GitError {
    /// The remote refused the credentials, or asked for some.
    public static let authenticationCode: Int32 = GIT_EAUTH.rawValue
    public var isAuthentication: Bool { code == Self.authenticationCode }

    /// The HTTP status the server answered with, when that was the failure
    /// (libgit2: "unexpected http status code: 403"), e.g. 403 for a token
    /// that may not write to the repository.
    public var httpStatus: Int? {
        guard let range = message.range(of: "http status code: ") else { return nil }
        return Int(message[range.upperBound...].prefix { $0.isNumber })
    }
}

extension Repository {
    /// Clones the repository at `url` (HTTPS) into `workTree`, which must not
    /// exist yet, with its git directory at `gitDirectory` (as `create`:
    /// nothing git-related is written into the working tree).
    ///
    /// `progress` is called on the cloning thread; returning false cancels.
    /// On failure or cancellation nothing is left behind.
    public static func clone(from url: String, gitDirectory: URL, workTree: URL, credentials: Credentials? = nil,
                             progress: @escaping (CloneProgress) -> Bool = { _ in true }) throws -> Repository {
        LibGit2.ensureInitialized()
        let fm = FileManager.default
        guard !fm.fileExists(atPath: workTree.path), !fm.fileExists(atPath: gitDirectory.path) else {
            throw GitError(code: GIT_EEXISTS.rawValue, message: "同じ名前のフォルダがすでにあります")
        }
        // libgit2 attaches the working tree by its real path, so it must exist.
        try fm.createDirectory(at: workTree, withIntermediateDirectories: true)
        try fm.createDirectory(at: gitDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = TransferContext(gitDirectory: gitDirectory.path, workTree: workTree.path,
                                   credentials: credentials, onProgress: progress)
        let payload = Unmanaged.passUnretained(context).toOpaque()

        var opts = git_clone_options()
        try check(git_clone_options_init(&opts, UInt32(GIT_CLONE_OPTIONS_VERSION)), "clone options")
        opts.checkout_opts.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        opts.checkout_opts.progress_payload = payload
        opts.checkout_opts.progress_cb = { _, completed, total, payload in
            let ctx = TransferContext.from(payload)
            _ = ctx.report(CloneProgress(phase: .checkingOut, completed: completed, total: total, receivedBytes: 0))
        }
        context.install(on: &opts.fetch_opts.callbacks, payload: payload)
        // Our repository: its git directory apart, the working tree attached
        // only in memory (no gitlink file in the project folder).
        opts.repository_cb_payload = payload
        opts.repository_cb = { out, _, _, payload in
            let ctx = TransferContext.from(payload)
            var initOpts = git_repository_init_options()
            var code = git_repository_init_options_init(&initOpts, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION))
            guard code == 0 else { return code }
            initOpts.flags = GIT_REPOSITORY_INIT_BARE.rawValue | GIT_REPOSITORY_INIT_MKPATH.rawValue
                | GIT_REPOSITORY_INIT_NO_REINIT.rawValue
            var repo: OpaquePointer?
            code = git_repository_init_ext(&repo, ctx.gitDirectory, &initOpts)
            guard code == 0 else { return code }
            code = git_repository_set_workdir(repo, ctx.workTree, 0)
            guard code == 0 else {
                git_repository_free(repo)
                return code
            }
            out?.pointee = repo
            return 0
        }

        var repo: OpaquePointer?
        let code = withExtendedLifetime(context) {
            git_clone(&repo, url, workTree.path, &opts)
        }
        // Checking out cannot be stopped midway: a cancel then undoes the clone.
        guard code == 0, let repo, !context.cancelled else {
            if let repo { git_repository_free(repo) }
            try? fm.removeItem(at: workTree)
            try? fm.removeItem(at: gitDirectory)
            if context.cancelled {
                throw GitError(code: GIT_EUSER.rawValue, message: "複製を中止しました")
            }
            throw context.error(for: code, "複製できません")
        }
        git_repository_free(repo)
        // Reopen the usual way, so the instance is like any other.
        return try open(gitDirectory: gitDirectory, workTree: workTree)
    }
}
