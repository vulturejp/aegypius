import Foundation
import Testing
@testable import GitKit

@Suite struct CloneTests {
    private func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("GitKitClone-\(UUID().uuidString)")
    }

    /// A source repository with two commits; returns its git directory.
    private func makeSource(in root: URL) throws -> URL {
        let work = root.appendingPathComponent("source")
        let git = root.appendingPathComponent("source.git")
        try FileManager.default.createDirectory(at: work.appendingPathComponent("util"), withIntermediateDirectories: true)
        try "module example\n".write(to: work.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
        try "package main\n".write(to: work.appendingPathComponent("main.go"), atomically: true, encoding: .utf8)
        let repo = try Repository.create(gitDirectory: git, workTree: work)
        let author = Signature(name: "A", email: "a@example.com")
        try repo.commit(repo.status(), message: "first", author: author)
        try "package util\n".write(to: work.appendingPathComponent("util/util.go"), atomically: true, encoding: .utf8)
        try repo.commit(repo.status(), message: "second", author: author)
        return git
    }

    @Test func cloneKeepsGitApartFromWorkTree() throws {
        let root = temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeSource(in: root)
        let work = root.appendingPathComponent("Documents/example")
        let git = root.appendingPathComponent("Git/example.git")
        var phases: Set<String> = []
        let repo = try Repository.clone(from: source.path, gitDirectory: git, workTree: work) { p in
            phases.insert("\(p.phase)")
            return true
        }
        #expect(try repo.currentBranch() == "main")
        #expect(try repo.log().map(\.summary) == ["second", "first"])
        #expect(try repo.status().isEmpty)
        let items = try FileManager.default.contentsOfDirectory(atPath: work.path).sorted()
        #expect(items == ["go.mod", "main.go", "util"]) // no .git
        #expect(phases.contains("checkingOut"))
        // It opens again like a repository the app created.
        let again = try Repository.open(gitDirectory: git, workTree: work)
        #expect(try again.log().count == 2)
    }

    @Test func failedCloneLeavesNothing() throws {
        let root = temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let work = root.appendingPathComponent("Documents/missing")
        let git = root.appendingPathComponent("Git/missing.git")
        #expect(throws: GitError.self) {
            try Repository.clone(from: root.appendingPathComponent("nothing").path, gitDirectory: git, workTree: work)
        }
        #expect(!FileManager.default.fileExists(atPath: work.path))
        #expect(!FileManager.default.fileExists(atPath: git.path))
    }

    @Test func cancelledCloneLeavesNothing() throws {
        let root = temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeSource(in: root)
        let work = root.appendingPathComponent("Documents/example")
        let git = root.appendingPathComponent("Git/example.git")
        let error = #expect(throws: GitError.self) {
            try Repository.clone(from: source.path, gitDirectory: git, workTree: work) { _ in false }
        }
        #expect(error?.message == "複製を中止しました")
        #expect(!FileManager.default.fileExists(atPath: work.path))
        #expect(!FileManager.default.fileExists(atPath: git.path))
    }

    @Test func refusesExistingFolder() throws {
        let root = temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeSource(in: root)
        let work = root.appendingPathComponent("source") // exists
        #expect(throws: GitError.self) {
            try Repository.clone(from: source.path, gitDirectory: root.appendingPathComponent("x.git"), workTree: work)
        }
        #expect(FileManager.default.fileExists(atPath: work.appendingPathComponent("main.go").path))
    }

    /// Real HTTPS (system TLS): `GITKIT_ONLINE=1 swift test`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GITKIT_ONLINE"] == "1"))
    func cloneOverHTTPS() throws {
        let root = temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try Repository.clone(from: "https://github.com/octocat/Hello-World.git",
                                        gitDirectory: root.appendingPathComponent("hello.git"),
                                        workTree: root.appendingPathComponent("hello"))
        #expect(try !repo.log().isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("hello/README").path))
    }
}
