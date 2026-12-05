import Clibgit2
import Foundation

/// An error from libgit2, with its message.
public struct GitError: Error, LocalizedError, Sendable, Equatable {
    /// The libgit2 error code (`git_error_code`), e.g. -3 for not found.
    public let code: Int32
    public let message: String

    public var errorDescription: String? { message }

    public static let notFoundCode: Int32 = GIT_ENOTFOUND.rawValue

    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }

    /// The last libgit2 error of this thread.
    static func last(_ code: Int32, _ context: String) -> GitError {
        let detail = git_error_last().flatMap { $0.pointee.message.map { String(cString: $0) } }
        return GitError(code: code, message: detail.map { "\(context): \($0)" } ?? context)
    }
}

/// libgit2 is initialized once for the process (it is never shut down).
enum LibGit2 {
    private static let initialized: Void = {
        git_libgit2_init()
    }()

    static func ensureInitialized() { _ = initialized }
}

/// Throws the last libgit2 error when `code` is negative.
@discardableResult
func check(_ code: Int32, _ context: @autoclosure () -> String) throws -> Int32 {
    if code < 0 { throw GitError.last(code, context()) }
    return code
}

/// A git_strarray of `strings`, valid inside `body`.
func withStrArray<T>(_ strings: [String], _ body: (UnsafeMutablePointer<git_strarray>) throws -> T) rethrows -> T {
    let cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    defer { cStrings.forEach { free($0) } }
    var pointers = cStrings
    return try pointers.withUnsafeMutableBufferPointer { buffer in
        var array = git_strarray(strings: buffer.baseAddress, count: buffer.count)
        return try body(&array)
    }
}

extension git_oid {
    var hex: String {
        var oid = self
        return git_oid_tostr_s(&oid).map { String(cString: $0) } ?? ""
    }
}
