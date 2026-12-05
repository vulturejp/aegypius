import Foundation
import GitKit
import Security

/// HTTPS credentials for git remotes, one per host, in the Keychain (this
/// device only: not synced with iCloud Keychain). GitHub sign-in will store
/// its token here as well.
enum CredentialStore {
    static func load(host: String) -> Credentials? {
        var query = baseQuery(host: host)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8) else { return nil }
        return Credentials(username: item[kSecAttrAccount as String] as? String ?? "", password: password)
    }

    static func save(_ credentials: Credentials, host: String) {
        delete(host: host)
        var item = baseQuery(host: host)
        item[kSecAttrAccount as String] = credentials.username
        item[kSecValueData as String] = Data(credentials.password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrLabel as String] = "Git (\(host))"
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(host: String) {
        SecItemDelete(baseQuery(host: host) as CFDictionary)
    }

    private static func baseQuery(host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrServer as String: host,
            kSecAttrProtocol as String: kSecAttrProtocolHTTPS,
            kSecAttrSynchronizable as String: false,
        ]
    }

    /// The host of an HTTPS remote URL ("github.com").
    static func host(of url: String?) -> String? {
        url.flatMap { URL(string: $0) }.flatMap { $0.scheme?.lowercased() == "https" ? $0.host?.lowercased() : nil }
    }
}
