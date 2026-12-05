import Foundation
import GitKit

/// The GitHub account of the personal access token added in Settings
/// (app-wide: every project's pushes and pulls to github.com use it). The
/// token is in the Keychain (`CredentialStore`, host github.com); the profile
/// shown in Settings is in UserDefaults.
struct GitHubAccount: Codable, Equatable {
    static let host = "github.com"
    private static let defaultsKey = "githubAccount"

    let id: Int
    let login: String
    let name: String?
    let email: String?
    let avatarURL: URL?

    /// The address commits use when the profile hides its email.
    var commitEmail: String { email ?? "\(id)+\(login)@users.noreply.github.com" }

    /// The signed-in account (its token must still be in the Keychain).
    static var current: GitHubAccount? {
        guard CredentialStore.load(host: host) != nil,
              let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(GitHubAccount.self, from: data)
    }

    /// Checks the token with GitHub and saves it with the profile.
    static func add(token: String) async throws -> GitHubAccount {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TokenError.unexpected }
        guard http.statusCode == 200 else {
            throw http.statusCode == 401 ? TokenError.badToken : TokenError.status(http.statusCode)
        }
        struct User: Decodable {
            let id: Int
            let login: String
            let name: String?
            let email: String?
            let avatar_url: String?
        }
        let user = try JSONDecoder().decode(User.self, from: data)
        let account = GitHubAccount(id: user.id, login: user.login, name: user.name, email: user.email,
                                    avatarURL: user.avatar_url.flatMap(URL.init(string:)))
        CredentialStore.save(Credentials(username: user.login, password: token), host: host)
        UserDefaults.standard.set(try JSONEncoder().encode(account), forKey: defaultsKey)
        return account
    }

    #if DEBUG
    /// UI-test hook: `-fakegithub` signs in a made-up account (no network).
    static func addForUITests() {
        let account = GitHubAccount(id: 583231, login: "octocat", name: "The Octocat", email: nil,
                                    avatarURL: nil)
        CredentialStore.save(Credentials(username: "octocat", password: "test"), host: host)
        UserDefaults.standard.set(try? JSONEncoder().encode(account), forKey: defaultsKey)
    }
    #endif

    /// Why GitHub refused a push to `remoteURL` (HTTP 403) with the saved
    /// token: the repository is not among the token's repositories, or the
    /// token may only read it. nil when it cannot tell.
    static func explainPushRefusal(remoteURL: String) async -> String? {
        guard let credentials = CredentialStore.load(host: host),
              let url = URL(string: remoteURL), url.host?.lowercased() == host else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let owner = parts[0]
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(owner)/\(repo)")!)
        request.setValue("Bearer \(credentials.password)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        let name = "\(owner)/\(repo)"
        // 404: the token does not see the repository. 200: it sees it (a
        // public one always is) but may not write. The fix is the same.
        guard status == 404 || status == 200 else { return nil }
        let lead = status == 404
            ? "このトークンでは「\(name)」にアクセスできません。"
            : "このトークンには「\(name)」への書き込み権限がありません。"
        return lead + """

            GitHub のトークンの設定（Settings › Developer settings › Fine-grained tokens › トークン › Edit）で：
            1. Repository access を「Only select repositories」にして「\(name)」を選ぶ（または All repositories）。「Public repositories」は読み取り専用です。
            2. Permissions の「Add permissions」で Contents を追加し、Access を「Read and write」にする。
            3. 「Update」で保存して、もう一度プッシュする（トークンを追加し直す必要はありません）。
            """
    }

    /// Removes the token from this device (not from GitHub).
    static func remove() {
        CredentialStore.delete(host: host)
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    enum TokenError: LocalizedError {
        case badToken, status(Int), unexpected
        var errorDescription: String? {
            switch self {
            case .badToken: "トークンが正しくないか、有効期限が切れています。"
            case .status(let code): "GitHub に接続できませんでした（\(code)）。"
            case .unexpected: "GitHub に接続できませんでした。"
            }
        }
    }
}

extension CredentialStore {
    /// Hosts with saved credentials (Accounts lists them).
    static func savedHosts() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrProtocol as String: kSecAttrProtocolHTTPS,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return Set(items.compactMap { $0[kSecAttrServer as String] as? String }).sorted()
    }
}
