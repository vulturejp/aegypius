import Clibgit2
import Foundation

/// What a pull did.
public enum PullResult: Sendable, Equatable {
    /// Nothing new on the remote.
    case upToDate
    /// The branch moved forward to the remote's commits.
    case fastForwarded
    /// Both had new commits; they were merged in a new commit.
    case merged
}

/// How the current branch compares with its remote-tracking branch (as
/// last fetched: no network).
public struct SyncStatus: Sendable, Equatable {
    /// Local commits not pushed yet.
    public let ahead: Int
    /// Fetched commits not pulled yet.
    public let behind: Int
    /// The remote has the branch (it was pushed or fetched at least once).
    public let isPublished: Bool
}

extension Repository {
    public static let defaultRemote = "origin"

    // MARK: Remote

    /// The URL of the remote, nil when there is none.
    public func remoteURL(_ name: String = defaultRemote) -> String? {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, pointer, name) == 0 else { return nil }
        defer { git_remote_free(remote) }
        return git_remote_url(remote).map { String(cString: $0) }
    }

    /// Adds the remote, or changes its URL.
    public func setRemote(_ name: String = defaultRemote, url: String) throws {
        if remoteURL(name) != nil {
            try check(git_remote_set_url(pointer, name, url), "リモートを変更できません")
        } else {
            var remote: OpaquePointer?
            try check(git_remote_create(&remote, pointer, name, url), "リモートを追加できません")
            git_remote_free(remote)
        }
    }

    /// The current branch against `origin/<branch>`; nil when HEAD is detached.
    public func syncStatus(remote: String = defaultRemote) throws -> SyncStatus? {
        guard let branch = try currentBranch() else { return nil }
        var local = git_oid()
        guard git_reference_name_to_id(&local, pointer, "refs/heads/\(branch)") == 0 else {
            return SyncStatus(ahead: 0, behind: 0, isPublished: false) // no commit yet
        }
        var upstream = git_oid()
        guard git_reference_name_to_id(&upstream, pointer, "refs/remotes/\(remote)/\(branch)") == 0 else {
            return SyncStatus(ahead: try commitCount(from: local), behind: 0, isPublished: false)
        }
        var ahead = 0, behind = 0
        try check(git_graph_ahead_behind(&ahead, &behind, pointer, &local, &upstream), "履歴を比べられません")
        return SyncStatus(ahead: ahead, behind: behind, isPublished: true)
    }

    private func commitCount(from id: git_oid) throws -> Int {
        var id = id
        var walk: OpaquePointer?
        try check(git_revwalk_new(&walk, pointer), "履歴を読めません")
        defer { git_revwalk_free(walk) }
        try check(git_revwalk_push(walk, &id), "履歴を読めません")
        var n = 0
        var next = git_oid()
        while git_revwalk_next(&next, walk) == 0 { n += 1 }
        return n
    }

    // MARK: Push

    /// Pushes the current branch to the same branch of the remote, and makes
    /// that its upstream.
    public func push(remote name: String = defaultRemote, credentials: Credentials? = nil) throws {
        guard let branch = try currentBranch() else {
            throw GitError(code: GIT_EINVALID.rawValue, message: "ブランチがないためプッシュできません")
        }
        guard !isEmpty else {
            throw GitError(code: GIT_EINVALID.rawValue, message: "コミットがありません。先にコミットしてください。")
        }
        var remote: OpaquePointer?
        try check(git_remote_lookup(&remote, pointer, name), "リモート「\(name)」がありません")
        defer { git_remote_free(remote) }

        let context = TransferContext(credentials: credentials)
        let payload = Unmanaged.passUnretained(context).toOpaque()
        var opts = git_push_options()
        try check(git_push_options_init(&opts, UInt32(GIT_PUSH_OPTIONS_VERSION)), "push options")
        context.install(on: &opts.callbacks, payload: payload)
        opts.callbacks.push_update_reference = { _, status, payload in
            if let status { TransferContext.from(payload).pushRejection = String(cString: status) }
            return 0
        }
        let refspec = "refs/heads/\(branch):refs/heads/\(branch)"
        let code = withExtendedLifetime(context) {
            withStrArray([refspec]) { git_remote_push(remote, $0, &opts) }
        }
        // libgit2 itself refuses a push the remote would not fast-forward.
        if code == GIT_ENONFASTFORWARD.rawValue { throw Self.behindError }
        if code < 0 { throw context.error(for: code, "プッシュできません") }
        if context.pushRejection != nil { throw Self.behindError }

        // Track the remote branch (as `git push -u`); harmless when it already does.
        var ref: OpaquePointer?
        if git_branch_lookup(&ref, pointer, branch, GIT_BRANCH_LOCAL) == 0 {
            _ = git_branch_set_upstream(ref, "\(name)/\(branch)")
            git_reference_free(ref)
        }
    }

    private static let behindError = GitError(
        code: GIT_ENONFASTFORWARD.rawValue,
        message: "リモートにこのデバイスにないコミットがあります。先にプルしてから、もう一度プッシュしてください。")

    // MARK: Fetch and pull

    /// Downloads the remote's branches (refs/remotes/<remote>/…).
    public func fetch(remote name: String = defaultRemote, credentials: Credentials? = nil) throws {
        var remote: OpaquePointer?
        try check(git_remote_lookup(&remote, pointer, name), "リモート「\(name)」がありません")
        defer { git_remote_free(remote) }
        let context = TransferContext(credentials: credentials)
        let payload = Unmanaged.passUnretained(context).toOpaque()
        var opts = git_fetch_options()
        try check(git_fetch_options_init(&opts, UInt32(GIT_FETCH_OPTIONS_VERSION)), "fetch options")
        context.install(on: &opts.callbacks, payload: payload)
        let code = withExtendedLifetime(context) { git_remote_fetch(remote, nil, &opts, nil) }
        if code < 0 { throw context.error(for: code, "取得できません") }
    }

    /// Fetches, then brings the current branch up to date with the remote's:
    /// fast-forward, or a merge commit when both moved. Uncommitted changes
    /// are kept (a fast-forward that would overwrite them stops instead); a
    /// merge needs none, and stops without changing anything on conflicts.
    @discardableResult
    public func pull(remote name: String = defaultRemote, credentials: Credentials? = nil,
                     author: Signature) throws -> PullResult {
        guard let branch = try currentBranch() else {
            throw GitError(code: GIT_EINVALID.rawValue, message: "ブランチがないためプルできません")
        }
        try fetch(remote: name, credentials: credentials)

        var theirsRef: OpaquePointer?
        guard git_reference_lookup(&theirsRef, pointer, "refs/remotes/\(name)/\(branch)") == 0 else {
            throw GitError(code: GIT_ENOTFOUND.rawValue, message: "リモートにブランチ「\(branch)」がありません")
        }
        defer { git_reference_free(theirsRef) }
        var theirs: OpaquePointer?
        try check(git_annotated_commit_from_ref(&theirs, pointer, theirsRef), "リモートのコミットを読めません")
        defer { git_annotated_commit_free(theirs) }

        var analysis = git_merge_analysis_t(rawValue: 0)
        var preference = git_merge_preference_t(rawValue: 0)
        var heads: [OpaquePointer?] = [theirs]
        _ = try heads.withUnsafeMutableBufferPointer { buffer in
            try check(git_merge_analysis(&analysis, &preference, pointer, buffer.baseAddress, 1), "比べられません")
        }
        let theirID = git_annotated_commit_id(theirs)!.pointee

        if analysis.rawValue & GIT_MERGE_ANALYSIS_UP_TO_DATE.rawValue != 0 {
            return .upToDate
        }
        if analysis.rawValue & (GIT_MERGE_ANALYSIS_FASTFORWARD.rawValue | GIT_MERGE_ANALYSIS_UNBORN.rawValue) != 0 {
            try fastForward(branch: branch, to: theirID)
            return .fastForwarded
        }
        try merge(theirs, theirID: theirID, branch: branch, remote: name, author: author)
        return .merged
    }

    /// Checks out the commit (keeping uncommitted changes that don't
    /// conflict) and moves the branch to it.
    private func fastForward(branch: String, to id: git_oid) throws {
        var id = id
        var commit: OpaquePointer?
        try check(git_commit_lookup(&commit, pointer, &id), "コミットを読めません")
        defer { git_commit_free(commit) }
        var opts = git_checkout_options()
        try check(git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)), "checkout options")
        opts.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        let code = git_checkout_tree(pointer, commit, &opts)
        if code == GIT_ECONFLICT.rawValue {
            throw GitError(code: code, message: "リモートの変更が、コミットしていない変更と重なっています。先にコミットするか、変更を取り消してください。")
        }
        try check(code, "ファイルを更新できません")
        let refName = "refs/heads/\(branch)"
        var ref: OpaquePointer?
        if git_reference_lookup(&ref, pointer, refName) == 0 {
            var moved: OpaquePointer?
            defer { git_reference_free(ref); if moved != nil { git_reference_free(moved) } }
            try check(git_reference_set_target(&moved, ref, &id, "pull: fast-forward"), "ブランチを進められません")
        } else {
            var created: OpaquePointer?
            try check(git_reference_create(&created, pointer, refName, &id, 0, "pull: fast-forward"), "ブランチを作れません")
            git_reference_free(created)
        }
    }

    /// Merges `theirs` into a clean working tree and commits; on conflicts
    /// everything is put back as it was.
    private func merge(_ theirs: OpaquePointer?, theirID: git_oid, branch: String, remote: String,
                       author: Signature) throws {
        guard try status().isEmpty else {
            throw GitError(code: GIT_EUNCOMMITTED.rawValue,
                           message: "リモートとこのデバイスの両方に新しいコミットがあります。まとめる前に、コミットしていない変更をコミットしてください。")
        }
        var mergeOpts = git_merge_options()
        try check(git_merge_options_init(&mergeOpts, UInt32(GIT_MERGE_OPTIONS_VERSION)), "merge options")
        var checkoutOpts = git_checkout_options()
        try check(git_checkout_options_init(&checkoutOpts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)), "checkout options")
        checkoutOpts.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
        var heads: [OpaquePointer?] = [theirs]
        _ = try heads.withUnsafeMutableBufferPointer { buffer in
            try check(git_merge(pointer, buffer.baseAddress, 1, &mergeOpts, &checkoutOpts), "まとめられません")
        }

        var index: OpaquePointer?
        try check(git_repository_index(&index, pointer), "インデックスを開けません")
        defer { git_index_free(index) }
        if git_index_has_conflicts(index) == 1 {
            try abortMerge()
            throw GitError(code: GIT_EMERGECONFLICT.rawValue,
                           message: "リモートの変更とこのデバイスの変更が同じ箇所で重なっているため、まとめられませんでした。ファイルは元のままです。")
        }
        var treeID = git_oid()
        try check(git_index_write_tree(&treeID, index), "ツリーを作れません")
        var tree: OpaquePointer?
        try check(git_tree_lookup(&tree, pointer, &treeID), "ツリーを読めません")
        defer { git_tree_free(tree) }

        var ours: OpaquePointer?, theirsCommit: OpaquePointer?
        var ourID = git_oid(), theirID = theirID
        try check(git_reference_name_to_id(&ourID, pointer, "HEAD"), "HEAD を読めません")
        try check(git_commit_lookup(&ours, pointer, &ourID), "コミットを読めません")
        defer { git_commit_free(ours) }
        try check(git_commit_lookup(&theirsCommit, pointer, &theirID), "コミットを読めません")
        defer { git_commit_free(theirsCommit) }

        var signature: UnsafeMutablePointer<git_signature>?
        try check(git_signature_now(&signature, author.name, author.email), "作成者が正しくありません")
        defer { git_signature_free(signature) }
        var commitID = git_oid()
        var parents: [OpaquePointer?] = [ours, theirsCommit]
        _ = try parents.withUnsafeMutableBufferPointer { buffer in
            try check(git_commit_create(&commitID, pointer, "HEAD", signature, signature, nil,
                                        "Merge branch '\(branch)' of \(remoteURL(remote) ?? remote)\n", tree,
                                        buffer.count, buffer.baseAddress),
                      "コミットできません")
        }
        _ = git_repository_state_cleanup(pointer)
    }

    /// Puts HEAD's files back after a failed merge (the tree was clean before).
    private func abortMerge() throws {
        var opts = git_checkout_options()
        try check(git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)), "checkout options")
        opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
        try check(git_checkout_head(pointer, &opts), "元に戻せません")
        // New files the merge brought in are not in HEAD: remove them.
        for change in try status() where change.kind == .added {
            try? FileManager.default.removeItem(at: workTree.appendingPathComponent(change.path))
        }
        var index: OpaquePointer?
        if git_repository_index(&index, pointer) == 0 {
            var head: OpaquePointer?
            if git_revparse_single(&head, pointer, "HEAD^{tree}") == 0 {
                _ = git_index_read_tree(index, head)
                _ = git_index_write(index)
                git_object_free(head)
            }
            git_index_free(index)
        }
        _ = git_repository_state_cleanup(pointer)
    }
}
