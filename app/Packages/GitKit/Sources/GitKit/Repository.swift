import Clibgit2
import Foundation

/// A git repository whose git directory is kept apart from its working tree.
///
/// The working tree is a project folder, which may be in iCloud Drive; the
/// git directory stays on the device (it must not sync: iCloud would mix the
/// index and refs of several devices). Nothing is written into the working
/// tree: no `.git` folder or gitlink file.
///
/// Not thread-safe: use one instance from one thread (or actor) at a time.
public final class Repository {
    let pointer: OpaquePointer
    public let gitDirectory: URL
    public let workTree: URL

    private init(pointer: OpaquePointer, gitDirectory: URL, workTree: URL) {
        self.pointer = pointer
        self.gitDirectory = gitDirectory
        self.workTree = workTree
    }

    deinit {
        git_repository_free(pointer)
    }

    /// Creates an empty repository for `workTree`, its git directory at `gitDirectory`.
    public static func create(gitDirectory: URL, workTree: URL, initialBranch: String = "main") throws -> Repository {
        LibGit2.ensureInitialized()
        var opts = git_repository_init_options()
        try check(git_repository_init_options_init(&opts, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION)), "init options")
        // Bare: git writes no gitlink into the working tree, which is
        // attached only in memory (see `attach`).
        opts.flags = GIT_REPOSITORY_INIT_BARE.rawValue | GIT_REPOSITORY_INIT_MKPATH.rawValue
            | GIT_REPOSITORY_INIT_NO_REINIT.rawValue
        var repo: OpaquePointer?
        try initialBranch.withCString { head in
            opts.initial_head = head
            try check(git_repository_init_ext(&repo, gitDirectory.path, &opts), "リポジトリを作成できません")
        }
        return try attach(repo!, gitDirectory: gitDirectory, workTree: workTree)
    }

    /// Opens the repository at `gitDirectory` for `workTree`.
    public static func open(gitDirectory: URL, workTree: URL) throws -> Repository {
        LibGit2.ensureInitialized()
        var repo: OpaquePointer?
        try check(git_repository_open_ext(&repo, gitDirectory.path, GIT_REPOSITORY_OPEN_NO_SEARCH.rawValue, nil),
                  "リポジトリを開けません")
        return try attach(repo!, gitDirectory: gitDirectory, workTree: workTree)
    }

    private static func attach(_ repo: OpaquePointer, gitDirectory: URL, workTree: URL) throws -> Repository {
        let r = Repository(pointer: repo, gitDirectory: gitDirectory, workTree: workTree)
        // update_gitlink 0: the working tree and the git config are left alone.
        try check(git_repository_set_workdir(repo, workTree.path, 0), "作業フォルダを設定できません")
        return r
    }

    // MARK: Branch

    /// The current branch (also before the first commit), nil when HEAD is detached.
    public func currentBranch() throws -> String? {
        var head: OpaquePointer?
        try check(git_reference_lookup(&head, pointer, "HEAD"), "HEAD を読めません")
        defer { git_reference_free(head) }
        guard let target = git_reference_symbolic_target(head) else { return nil }
        let name = String(cString: target)
        let prefix = "refs/heads/"
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }

    /// No commit yet (the current branch is unborn). Not
    /// `git_repository_is_empty`, which also requires HEAD to name the
    /// default branch ("master" unless configured).
    public var isEmpty: Bool {
        git_repository_head_unborn(pointer) == 1
    }

    // MARK: Status

    /// The files that differ from the last commit, untracked ones included
    /// (ignored ones are not).
    public func status() throws -> [FileChange] {
        var opts = git_status_options()
        try check(git_status_options_init(&opts, UInt32(GIT_STATUS_OPTIONS_VERSION)), "status options")
        opts.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR
        opts.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue
            | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
            | GIT_STATUS_OPT_RENAMES_HEAD_TO_INDEX.rawValue
            | GIT_STATUS_OPT_RENAMES_INDEX_TO_WORKDIR.rawValue
            | GIT_STATUS_OPT_EXCLUDE_SUBMODULES.rawValue
            | GIT_STATUS_OPT_SORT_CASE_INSENSITIVELY.rawValue
        var list: OpaquePointer?
        try check(git_status_list_new(&list, pointer, &opts), "変更を調べられません")
        defer { git_status_list_free(list) }

        var changes: [FileChange] = []
        for i in 0..<git_status_list_entrycount(list) {
            guard let entry = git_status_byindex(list, i)?.pointee else { continue }
            let s = entry.status.rawValue
            func has(_ flag: git_status_t) -> Bool { s & flag.rawValue != 0 }
            let workdirFlags = GIT_STATUS_WT_NEW.rawValue | GIT_STATUS_WT_MODIFIED.rawValue
                | GIT_STATUS_WT_DELETED.rawValue | GIT_STATUS_WT_RENAMED.rawValue | GIT_STATUS_WT_TYPECHANGE.rawValue
            guard let delta = (s & workdirFlags != 0 ? entry.index_to_workdir : nil) ?? entry.head_to_index
                    ?? entry.index_to_workdir else { continue }
            let kind: ChangeKind
            if has(GIT_STATUS_CONFLICTED) {
                kind = .conflicted
            } else if has(GIT_STATUS_WT_NEW) || has(GIT_STATUS_INDEX_NEW) {
                kind = .added
            } else if has(GIT_STATUS_WT_DELETED) || has(GIT_STATUS_INDEX_DELETED) {
                kind = .deleted
            } else if has(GIT_STATUS_WT_RENAMED) || has(GIT_STATUS_INDEX_RENAMED) {
                kind = .renamed
            } else if has(GIT_STATUS_WT_TYPECHANGE) || has(GIT_STATUS_INDEX_TYPECHANGE) {
                kind = .typeChanged
            } else if has(GIT_STATUS_WT_MODIFIED) || has(GIT_STATUS_INDEX_MODIFIED) {
                kind = .modified
            } else {
                continue // current or ignored
            }
            let newPath = delta.pointee.new_file.path.map { String(cString: $0) }
            let oldPath = delta.pointee.old_file.path.map { String(cString: $0) }
            guard let path = newPath ?? oldPath else { continue }
            changes.append(FileChange(path: path, oldPath: kind == .renamed && oldPath != path ? oldPath : nil, kind: kind))
        }
        return changes
    }

    // MARK: Commit

    /// Commits these changes of the working tree (others stay uncommitted)
    /// on the current branch. Returns the new commit.
    @discardableResult
    public func commit(_ changes: [FileChange], message: String, author: Signature) throws -> Commit {
        var index: OpaquePointer?
        try check(git_repository_index(&index, pointer), "インデックスを開けません")
        defer { git_index_free(index) }
        let fm = FileManager.default
        for path in Set(changes.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }) {
            if fm.fileExists(atPath: workTree.appendingPathComponent(path).path) {
                try check(git_index_add_bypath(index, path), "追加できません: \(path)")
            } else {
                let code = git_index_remove_bypath(index, path)
                if code < 0 && code != GIT_ENOTFOUND.rawValue { try check(code, "削除できません: \(path)") }
            }
        }
        try check(git_index_write(index), "インデックスを保存できません")

        var treeID = git_oid()
        try check(git_index_write_tree(&treeID, index), "ツリーを作れません")
        var tree: OpaquePointer?
        try check(git_tree_lookup(&tree, pointer, &treeID), "ツリーを読めません")
        defer { git_tree_free(tree) }

        var signature: UnsafeMutablePointer<git_signature>?
        try check(git_signature_now(&signature, author.name, author.email), "作成者が正しくありません")
        defer { git_signature_free(signature) }

        var parent: OpaquePointer?
        var parentID = git_oid()
        if git_reference_name_to_id(&parentID, pointer, "HEAD") == 0 {
            try check(git_commit_lookup(&parent, pointer, &parentID), "親コミットを読めません")
        }
        defer { if parent != nil { git_commit_free(parent) } }

        var commitID = git_oid()
        var parents: [OpaquePointer?] = parent.map { [$0] } ?? []
        _ = try parents.withUnsafeMutableBufferPointer { buffer in
            try check(git_commit_create(&commitID, pointer, "HEAD", signature, signature, nil, message, tree,
                                        buffer.count, buffer.baseAddress),
                      "コミットできません")
        }
        return try lookupCommit(commitID)
    }

    // MARK: History

    /// The commits reachable from HEAD, newest first.
    public func log(limit: Int = 200) throws -> [Commit] {
        guard !isEmpty else { return [] }
        var walk: OpaquePointer?
        try check(git_revwalk_new(&walk, pointer), "履歴を読めません")
        defer { git_revwalk_free(walk) }
        try check(git_revwalk_sorting(walk, GIT_SORT_TIME.rawValue), "履歴を読めません")
        try check(git_revwalk_push_head(walk), "履歴を読めません")
        var commits: [Commit] = []
        var id = git_oid()
        while commits.count < limit, git_revwalk_next(&id, walk) == 0 {
            commits.append(try lookupCommit(id))
        }
        return commits
    }

    private func lookupCommit(_ id: git_oid) throws -> Commit {
        var id = id
        var commit: OpaquePointer?
        try check(git_commit_lookup(&commit, pointer, &id), "コミットを読めません")
        defer { git_commit_free(commit) }
        let message = git_commit_message(commit).map { String(cString: $0) } ?? ""
        let summary = git_commit_summary(commit).map { String(cString: $0) } ?? ""
        let author = git_commit_author(commit)!.pointee
        return Commit(id: id.hex, summary: summary, message: message,
                      author: Signature(name: author.name.map { String(cString: $0) } ?? "",
                                        email: author.email.map { String(cString: $0) } ?? ""),
                      date: Date(timeIntervalSince1970: TimeInterval(author.when.time)))
    }

    // MARK: Diff

    /// The differences of a changed file against the last commit.
    public func diff(_ change: FileChange) throws -> FileDiff {
        var headTree: OpaquePointer?
        if !isEmpty {
            var head: OpaquePointer?
            try check(git_revparse_single(&head, pointer, "HEAD^{tree}"), "HEAD を読めません")
            headTree = head
        }
        defer { if headTree != nil { git_tree_free(headTree) } }

        var opts = git_diff_options()
        try check(git_diff_options_init(&opts, UInt32(GIT_DIFF_OPTIONS_VERSION)), "diff options")
        opts.flags = GIT_DIFF_INCLUDE_UNTRACKED.rawValue | GIT_DIFF_SHOW_UNTRACKED_CONTENT.rawValue
            | GIT_DIFF_RECURSE_UNTRACKED_DIRS.rawValue | GIT_DIFF_DISABLE_PATHSPEC_MATCH.rawValue
        let paths = [change.path] + (change.oldPath.map { [$0] } ?? [])
        var diff: OpaquePointer?
        try withStrArray(paths) { pathspec in
            opts.pathspec = pathspec.pointee
            try check(git_diff_tree_to_workdir_with_index(&diff, pointer, headTree, &opts), "差分を作れません")
        }
        defer { git_diff_free(diff) }
        if change.oldPath != nil {
            try check(git_diff_find_similar(diff, nil), "名前の変更を調べられません")
        }

        var hunks: [FileDiff.Hunk] = []
        var isBinary = false
        for d in 0..<git_diff_num_deltas(diff) {
            var patch: OpaquePointer?
            try check(git_patch_from_diff(&patch, diff, d), "差分を作れません")
            defer { git_patch_free(patch) }
            if let delta = git_diff_get_delta(diff, d), delta.pointee.flags & GIT_DIFF_FLAG_BINARY.rawValue != 0 {
                isBinary = true
            }
            guard patch != nil else { continue } // binary files have no patch
            for h in 0..<git_patch_num_hunks(patch) {
                var hunk: UnsafePointer<git_diff_hunk>?
                var lineCount = 0
                try check(git_patch_get_hunk(&hunk, &lineCount, patch, h), "差分を読めません")
                let header = withUnsafeBytes(of: hunk!.pointee.header) { raw in
                    String(decoding: raw.prefix(hunk!.pointee.header_len), as: UTF8.self)
                }.trimmingCharacters(in: .newlines)
                var lines: [FileDiff.Line] = []
                for l in 0..<lineCount {
                    var line: UnsafePointer<git_diff_line>?
                    try check(git_patch_get_line_in_hunk(&line, patch, h, l), "差分を読めません")
                    let ln = line!.pointee
                    let kind: FileDiff.Line.Kind
                    switch UInt8(bitPattern: ln.origin) {
                    case UInt8(ascii: "+"): kind = .added
                    case UInt8(ascii: "-"): kind = .removed
                    case UInt8(ascii: " "): kind = .context
                    default: continue // "\ No newline at end of file" markers
                    }
                    let bytes = UnsafeRawBufferPointer(start: ln.content, count: ln.content_len)
                    var text = String(decoding: bytes, as: UTF8.self)
                    if text.hasSuffix("\n") { text.removeLast() }
                    if text.hasSuffix("\r") { text.removeLast() }
                    lines.append(FileDiff.Line(kind: kind,
                                               oldNumber: ln.old_lineno >= 0 ? Int(ln.old_lineno) : nil,
                                               newNumber: ln.new_lineno >= 0 ? Int(ln.new_lineno) : nil,
                                               text: text))
                }
                hunks.append(FileDiff.Hunk(header: header, lines: lines))
            }
        }
        return FileDiff(path: change.path, isBinary: isBinary, hunks: hunks)
    }

    // MARK: Discarding

    /// Puts a changed file back as it was in the last commit (a new file is deleted).
    public func discard(_ change: FileChange) throws {
        let fm = FileManager.default
        switch change.kind {
        case .added:
            var index: OpaquePointer?
            try check(git_repository_index(&index, pointer), "インデックスを開けません")
            defer { git_index_free(index) }
            _ = git_index_remove_bypath(index, change.path)
            try check(git_index_write(index), "インデックスを保存できません")
            let url = workTree.appendingPathComponent(change.path)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        default:
            if change.kind == .renamed {
                let url = workTree.appendingPathComponent(change.path)
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            }
            var opts = git_checkout_options()
            try check(git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)), "checkout options")
            opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
            let paths = [change.oldPath ?? change.path]
            try withStrArray(paths) { pathspec in
                opts.paths = pathspec.pointee
                try check(git_checkout_head(pointer, &opts), "元に戻せません")
            }
        }
    }
}
