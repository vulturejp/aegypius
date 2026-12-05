import Foundation
import Testing
@testable import GitKit

/// Two devices (A and B) and a "server" repository, all local.
private struct Sandbox {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("GitKitRemote-\(UUID().uuidString)")
    let author = Signature(name: "Tester", email: "t@example.com")
    var server: URL { root.appendingPathComponent("server.git") }

    func work(_ name: String) -> URL { root.appendingPathComponent("\(name)/myapp") }
    func git(_ name: String) -> URL { root.appendingPathComponent("\(name)/Git/myapp.git") }

    func write(_ device: String, _ path: String, _ text: String) throws {
        let url = work(device).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ device: String, _ path: String) throws -> String {
        try String(contentsOf: work(device).appendingPathComponent(path), encoding: .utf8)
    }

    /// Device A with a first commit pushed to an empty server; device B cloned from it.
    func setUp() throws -> (a: Repository, b: Repository) {
        let unused = root.appendingPathComponent("server-unused")
        try FileManager.default.createDirectory(at: unused, withIntermediateDirectories: true)
        _ = try Repository.create(gitDirectory: server, workTree: unused)
        try FileManager.default.createDirectory(at: work("a"), withIntermediateDirectories: true)
        try write("a", "go.mod", "module myapp\n")
        try write("a", "main.go", "package main\n\nfunc main() {\n\tprintln(1)\n}\n")
        let a = try Repository.create(gitDirectory: git("a"), workTree: work("a"))
        try a.commit(a.status(), message: "first", author: author)
        try a.setRemote(url: server.path)
        try a.push()
        let b = try Repository.clone(from: server.path, gitDirectory: git("b"), workTree: work("b"))
        return (a, b)
    }

    func commitAll(_ repo: Repository, _ message: String) throws {
        try repo.commit(repo.status(), message: message, author: author)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct RemoteTests {
    @Test func pushThenPullFastForward() throws {
        let s = Sandbox()
        defer { s.cleanUp() }
        let (a, b) = try s.setUp()
        #expect(a.remoteURL() == s.server.path)
        #expect(try a.syncStatus() == SyncStatus(ahead: 0, behind: 0, isPublished: true))

        try s.write("a", "main.go", "package main\n\nfunc main() {\n\tprintln(2)\n}\n")
        try s.commitAll(a, "second")
        #expect(try a.syncStatus()?.ahead == 1)
        try a.push()
        #expect(try a.syncStatus()?.ahead == 0)

        #expect(try b.pull(author: s.author) == .fastForwarded)
        #expect(try s.read("b", "main.go").contains("println(2)"))
        #expect(try b.log().map(\.summary) == ["second", "first"])
        #expect(try b.status().isEmpty)
        #expect(try b.pull(author: s.author) == .upToDate)
    }

    @Test func pushBehindIsRefusedThenMerged() throws {
        let s = Sandbox()
        defer { s.cleanUp() }
        let (a, b) = try s.setUp()
        try s.write("a", "a.go", "package main\n")
        try s.commitAll(a, "from a")
        try a.push()
        try s.write("b", "b.go", "package main\n")
        try s.commitAll(b, "from b")

        let error = #expect(throws: GitError.self) { try b.push() }
        #expect(error?.message.contains("先にプル") == true)

        #expect(try b.pull(author: s.author) == .merged)
        #expect(FileManager.default.fileExists(atPath: s.work("b").appendingPathComponent("a.go").path))
        #expect(try b.status().isEmpty)
        #expect(try b.log().first?.summary.hasPrefix("Merge branch 'main'") == true)
        try b.push()
        #expect(try a.pull(author: s.author) == .fastForwarded)
        #expect(FileManager.default.fileExists(atPath: s.work("a").appendingPathComponent("b.go").path))
    }

    @Test func conflictingMergeChangesNothing() throws {
        let s = Sandbox()
        defer { s.cleanUp() }
        let (a, b) = try s.setUp()
        try s.write("a", "main.go", "package main\n\nfunc main() {\n\tprintln(\"a\")\n}\n")
        try s.write("a", "new.go", "package main\n")
        try s.commitAll(a, "a")
        try a.push()
        try s.write("b", "main.go", "package main\n\nfunc main() {\n\tprintln(\"b\")\n}\n")
        try s.commitAll(b, "b")
        let before = try b.log()

        let error = #expect(throws: GitError.self) { try b.pull(author: s.author) }
        #expect(error?.message.contains("重なって") == true)
        #expect(try s.read("b", "main.go").contains("println(\"b\")"))
        #expect(!FileManager.default.fileExists(atPath: s.work("b").appendingPathComponent("new.go").path))
        #expect(try b.status().isEmpty)
        #expect(try b.log() == before)
    }

    @Test func fastForwardKeepsOrProtectsLocalEdits() throws {
        let s = Sandbox()
        defer { s.cleanUp() }
        let (a, b) = try s.setUp()
        try s.write("a", "main.go", "package main\n\nfunc main() {\n\tprintln(3)\n}\n")
        try s.commitAll(a, "a")
        try a.push()
        // An uncommitted edit of the same file: the pull stops and keeps it.
        try s.write("b", "main.go", "package main // mine\n")
        let error = #expect(throws: GitError.self) { try b.pull(author: s.author) }
        #expect(error?.message.contains("コミットしていない変更") == true)
        #expect(try s.read("b", "main.go") == "package main // mine\n")
        // An edit of another file is kept across the fast-forward.
        try b.discard(b.status()[0])
        try s.write("b", "go.mod", "module myapp // mine\n")
        #expect(try b.pull(author: s.author) == .fastForwarded)
        #expect(try s.read("b", "go.mod") == "module myapp // mine\n")
        #expect(try s.read("b", "main.go").contains("println(3)"))
    }

    @Test func unpublishedBranchCountsCommits() throws {
        let s = Sandbox()
        defer { s.cleanUp() }
        try FileManager.default.createDirectory(at: s.work("a"), withIntermediateDirectories: true)
        try s.write("a", "main.go", "package main\n")
        let a = try Repository.create(gitDirectory: s.git("a"), workTree: s.work("a"))
        #expect(try a.syncStatus() == SyncStatus(ahead: 0, behind: 0, isPublished: false))
        try s.commitAll(a, "one")
        #expect(try a.syncStatus() == SyncStatus(ahead: 1, behind: 0, isPublished: false))
        #expect(a.remoteURL() == nil)
        #expect(throws: GitError.self) { try a.push() }
    }
}

@Suite struct GitErrorTests {
    @Test func httpStatusIsParsed() {
        #expect(GitError(code: -1, message: "プッシュできません: unexpected http status code: 403").httpStatus == 403)
        #expect(GitError(code: -1, message: "something else").httpStatus == nil)
    }
}
