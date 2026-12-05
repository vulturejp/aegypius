import Foundation

/// How a file differs from the last commit (the working tree against HEAD;
/// the app does not expose the index).
public enum ChangeKind: String, Sendable, Hashable {
    case added
    case modified
    case deleted
    case renamed
    case typeChanged
    case conflicted
}

/// A changed file of the working tree.
public struct FileChange: Sendable, Hashable, Identifiable {
    /// Path relative to the working tree, with "/" separators.
    public let path: String
    /// The former path of a renamed file.
    public let oldPath: String?
    public let kind: ChangeKind
    public var id: String { path }
}

/// The author or committer of a commit.
public struct Signature: Sendable, Equatable {
    public var name: String
    public var email: String
    public init(name: String, email: String) {
        self.name = name
        self.email = email
    }
}

public struct Commit: Sendable, Equatable, Identifiable {
    public let id: String
    public var shortID: String { String(id.prefix(7)) }
    /// The first line of the message.
    public let summary: String
    public let message: String
    public let author: Signature
    public let date: Date
}

/// The differences of one file between the last commit and the working tree.
public struct FileDiff: Sendable, Equatable {
    public let path: String
    public let isBinary: Bool
    public let hunks: [Hunk]

    public struct Hunk: Sendable, Equatable {
        /// "@@ -1,3 +1,4 @@ func main() {"
        public let header: String
        public let lines: [Line]
    }

    public struct Line: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case context, added, removed }
        public let kind: Kind
        /// Line numbers in the old and the new file (nil for added and removed lines).
        public let oldNumber: Int?
        public let newNumber: Int?
        /// The text without its line break.
        public let text: String
    }
}
