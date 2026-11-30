import Foundation

/// Run configuration: a global time limit and per-file command-line arguments.
/// "No limit" (0) is an advanced choice: it must be allowed first.
@MainActor
final class RunSettings: ObservableObject {
    static let limitedChoices = [5, 30, 60, 180]
    static let allowUnlimitedKey = "allowUnlimitedTime"

    /// The choices of the picker: "no limit" (0) only when allowed.
    var timeLimitChoices: [Int] { Self.limitedChoices + (allowUnlimited ? [0] : []) }

    @Published var timeLimitSeconds: Int {
        didSet { UserDefaults.standard.set(timeLimitSeconds, forKey: "timeLimitSeconds") }
    }
    /// "時間制限なしを許可（上級者向け）". Turning it off leaves "no limit" for 3 minutes.
    @Published var allowUnlimited: Bool {
        didSet {
            UserDefaults.standard.set(allowUnlimited, forKey: Self.allowUnlimitedKey)
            if !allowUnlimited && timeLimitSeconds == 0 { timeLimitSeconds = 180 }
        }
    }
    @Published private var argsByFile: [String: String] {
        didSet { UserDefaults.standard.set(argsByFile, forKey: "argsByFile") }
    }

    init() {
        let d = UserDefaults.standard
        let limit = d.object(forKey: "timeLimitSeconds") == nil ? 5 : d.integer(forKey: "timeLimitSeconds")
        timeLimitSeconds = limit
        // Someone who chose "no limit" before the setting existed keeps it.
        if d.object(forKey: Self.allowUnlimitedKey) == nil && limit == 0 {
            d.set(true, forKey: Self.allowUnlimitedKey)
        }
        allowUnlimited = d.bool(forKey: Self.allowUnlimitedKey)
        argsByFile = d.dictionary(forKey: "argsByFile") as? [String: String] ?? [:]
    }

    func args(for url: URL) -> String { argsByFile[url.lastPathComponent] ?? "" }

    func setArgs(_ args: String, for url: URL) {
        let trimmed = args.trimmingCharacters(in: .whitespaces)
        argsByFile[url.lastPathComponent] = trimmed.isEmpty ? nil : trimmed
    }

    static func label(forLimit s: Int) -> String {
        switch s {
        case 0: String(localized: "制限なし")
        case let s where s > 60 && s % 60 == 0: String(localized: "\(s / 60)分")
        default: String(localized: "\(s)秒")
        }
    }
}
