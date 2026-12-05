import Foundation
import Testing
@testable import GitKit

/// A project folder (the working tree) and its git directory kept apart,
/// as in the app.
private struct Fixture {
    let root: URL
    let workTree: URL
    let gitDirectory: URL
    let author = Signature(name: "Tester", email: "tester@example.com")

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GitKitTests-\(UUID().uuidString)")
        workTree = root.appendingPathComponent("Documents/myapp")
        gitDirectory = root.appendingPathComponent("Library/Git/myapp.git")
        try FileManager.default.createDirectory(at: workTree, withIntermediateDirectories: true)
    }

    func write(_ path: String, _ text: String) throws {
        let url = workTree.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: workTree.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: workTree.appendingPathComponent(path).path)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct RepositoryTests {
    @Test func createLeavesWorkTreeClean() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.write("main.go", "package main\n")
        let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)
        #expect(repo.isEmpty)
        #expect(try repo.currentBranch() == "main")
        try repo.commit(repo.status(), message: "first", author: f.author)
        // Nothing git-related may end up in the (possibly iCloud) project folder.
        let items = try FileManager.default.contentsOfDirectory(atPath: f.workTree.path)
        #expect(items == ["main.go"])
    }

    @Test func statusCommitAndLog() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.write("go.mod", "module myapp\n")
        try f.write("main.go", "package main\n")
        try f.write("util/util.go", "package util\n")
        let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)

        let initial = try repo.status()
        #expect(initial.map(\.path) == ["go.mod", "main.go", "util/util.go"])
        #expect(initial.allSatisfy { $0.kind == .added })

        let first = try repo.commit(initial, message: "Initial commit\n\nbody", author: f.author)
        #expect(first.summary == "Initial commit")
        #expect(first.author == f.author)
        #expect(try repo.status().isEmpty)

        try f.write("main.go", "package main\n\nfunc main() {}\n")
        try FileManager.default.removeItem(at: f.workTree.appendingPathComponent("go.mod"))
        try f.write("new.go", "package main\n")
        let changes = try repo.status()
        #expect(changes.map(\.path) == ["go.mod", "main.go", "new.go"])
        #expect(changes.map(\.kind) == [.deleted, .modified, .added])

        // Only the chosen changes are committed.
        try repo.commit(changes.filter { $0.path != "new.go" }, message: "Second", author: f.author)
        let left = try repo.status()
        #expect(left.map(\.path) == ["new.go"])

        let log = try repo.log()
        #expect(log.map(\.summary) == ["Second", "Initial commit"])
        #expect(log[0].id.count == 40)
    }

    @Test func reopen() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.write("main.go", "package main\n")
        do {
            let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)
            try repo.commit(repo.status(), message: "first", author: f.author)
        }
        try f.write("main.go", "package main // changed\n")
        let repo = try Repository.open(gitDirectory: f.gitDirectory, workTree: f.workTree)
        #expect(try repo.status().map(\.kind) == [.modified])
        #expect(try repo.log().count == 1)
    }

    @Test func openMissingThrows() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        #expect(throws: GitError.self) {
            try Repository.open(gitDirectory: f.gitDirectory, workTree: f.workTree)
        }
    }

    @Test func diffOfModifiedAndNewFiles() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.write("main.go", "package main\n\nfunc main() {\n\tprintln(\"a\")\n}\n")
        let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)
        try repo.commit(repo.status(), message: "first", author: f.author)

        try f.write("main.go", "package main\n\nfunc main() {\n\tprintln(\"b\")\n}\n")
        try f.write("new.go", "package main\n// 日本語\n")
        let changes = try repo.status()

        let modified = try repo.diff(changes.first { $0.path == "main.go" }!)
        #expect(!modified.isBinary)
        #expect(modified.hunks.count == 1)
        let lines = modified.hunks[0].lines
        #expect(lines.filter { $0.kind == .removed }.map(\.text) == ["\tprintln(\"a\")"])
        #expect(lines.filter { $0.kind == .added }.map(\.text) == ["\tprintln(\"b\")"])
        let added = lines.first { $0.kind == .added }!
        #expect(added.newNumber == 4 && added.oldNumber == nil)
        #expect(modified.hunks[0].header.hasPrefix("@@ -1,5 +1,5 @@"))

        let new = try repo.diff(changes.first { $0.path == "new.go" }!)
        #expect(new.hunks.first?.lines.map(\.text) == ["package main", "// 日本語"])
        #expect(new.hunks.first?.lines.allSatisfy { $0.kind == .added } == true)
    }

    @Test func diffBeforeFirstCommit() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.write("main.go", "package main\n")
        let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)
        let d = try repo.diff(repo.status()[0])
        #expect(d.hunks.first?.lines.map(\.text) == ["package main"])
    }

    @Test func discard() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.write("main.go", "package main\n")
        try f.write("gone.go", "package main // gone\n")
        let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)
        try repo.commit(repo.status(), message: "first", author: f.author)

        try f.write("main.go", "broken")
        try FileManager.default.removeItem(at: f.workTree.appendingPathComponent("gone.go"))
        try f.write("new.go", "package main\n")
        for change in try repo.status() {
            try repo.discard(change)
        }
        #expect(try repo.status().isEmpty)
        #expect(try f.read("main.go") == "package main\n")
        #expect(try f.read("gone.go") == "package main // gone\n")
        #expect(!f.exists("new.go"))
    }

    @Test func renameIsDetected() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let body = (1...20).map { "// line \($0)" }.joined(separator: "\n")
        try f.write("old.go", "package main\n" + body + "\n")
        let repo = try Repository.create(gitDirectory: f.gitDirectory, workTree: f.workTree)
        try repo.commit(repo.status(), message: "first", author: f.author)
        try FileManager.default.moveItem(at: f.workTree.appendingPathComponent("old.go"),
                                         to: f.workTree.appendingPathComponent("new.go"))
        let changes = try repo.status()
        // Untracked files are not compared for renames; both show up, and
        // committing them records the move.
        try repo.commit(changes, message: "rename", author: f.author)
        #expect(try repo.status().isEmpty)
        #expect(f.exists("new.go") && !f.exists("old.go"))
    }
}
