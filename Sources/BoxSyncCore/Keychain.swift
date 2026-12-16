import Foundation
import Security

struct KeychainError: Error, LocalizedError {
    let status: OSStatus
    var errorDescription: String? { "Schlüsselbund: \(SecCopyErrorMessageString(status, nil) as String? ?? "Fehler") (\(status))" }
}

/// Password and host-key storage in the data protection Keychain, shared by app and extension through one keychain
/// access group (needs the provisioning profile Xcode creates for the team).
/// Never logs or returns the secret anywhere but to the caller of `password`.
public enum Keychain {
    static let service = "de.martini-labs.BoxSync"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: AppGroup.keychainGroup,
         kSecUseDataProtectionKeychain as String: true]
    }

    /// Keychain account of a connection.
    public static func account(_ c: Config) -> String { "\(c.user)@\(c.host)" }

    public static func password(for c: Config) -> String? {
        var q = query(account(c))
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func hasPassword(for c: Config) -> Bool {
        var q = query(account(c))
        q[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    /// Throws when the Keychain refused (the caller shows the error).
    public static func setPassword(_ password: String, for c: Config) throws {
        let data = Data(password.utf8)
        let status = SecItemUpdate(query(account(c)) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = query(account(c))
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }

    // Pinned SSH host keys (public data, stored next to the password).
    static let hostKeyPrefix = "hostkey:"
    private static func hostKeyAccount(_ host: String, _ port: Int) -> String { "\(hostKeyPrefix)\(host):\(port)" }

    /// nil only when no pin exists; any other failure (denied, locked) throws so it can never pass as a first connect.
    static func hostKey(host: String, port: Int) throws -> String? {
        var q = query(hostKeyAccount(host, port))
        q[kSecReturnData as String] = true
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = out as? Data else { throw KeychainError(status: status) }
        return String(data: d, encoding: .utf8)
    }

    /// Add-only: an existing pin is never replaced, not even when `hostKey` failed to read it (a locked or broken Keychain
    /// would otherwise look like a first connect). A duplicate makes this return false and the connection is refused.
    static func pinHostKey(_ key: String, host: String, port: Int) -> Bool {
        var add = query(hostKeyAccount(host, port))
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: Items of the builds before the File Provider drive

/// The items of one keychain under `Keychain.service`, by account.
protocol KeychainItems {
    func accounts() throws -> [String]
    func read(_ account: String) throws -> Data?
    func add(_ data: Data, account: String) throws
    func delete(_ account: String) throws
}

/// `legacy`: the login keychain the builds before the File Provider drive used (same service and accounts, no access
/// group; only the unsandboxed app is on those items' access lists). Otherwise the shared data protection keychain.
struct SecKeychainItems: KeychainItems {
    let legacy: Bool

    private func query(_ account: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Keychain.service,
                                kSecUseDataProtectionKeychain as String: !legacy]
        if !legacy { q[kSecAttrAccessGroup as String] = AppGroup.keychainGroup }
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    func accounts() throws -> [String] {
        var q = query()
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = out as? [[String: Any]] else { throw KeychainError(status: status) }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = out as? Data else { throw KeychainError(status: status) }
        return d
    }

    func add(_ data: Data, account: String) throws {
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

extension Keychain {
    static let legacyMigratedKey = "keychainMigrated.v1"

    /// True once the app moved the old login-keychain items over (or found none); see `BoxSession.shared`.
    public static var legacyMigrated: Bool { AppGroup.defaults.bool(forKey: legacyMigratedKey) }

    /// Copies the password and host key items of the builds before the File Provider drive into the shared keychain,
    /// and deletes each old item only once its copy is stored. Run by the app (the extension cannot read the old
    /// items) before anything connects. Throws when an old item could not be read or copied; nothing connects then
    /// and the next app start tries again.
    public static func migrateLegacyItems() throws {
        try migrate(from: SecKeychainItems(legacy: true), to: SecKeychainItems(legacy: false))
        AppGroup.defaults.set(true, forKey: legacyMigratedKey)
    }

    static func migrate(from old: KeychainItems, to new: KeychainItems) throws {
        for account in try old.accounts() {
            guard let data = try old.read(account) else { continue }
            if let current = try new.read(account) {
                // A password typed since the upgrade is newer and stays. A host key pinned since the upgrade is exactly
                // the blind first-use pin this migration exists to prevent: the old, long-trusted pin replaces it.
                if current != data && account.hasPrefix(hostKeyPrefix) {
                    try new.delete(account)
                    try new.add(data, account: account)
                }
            } else {
                try new.add(data, account: account)
            }
            try? old.delete(account)   // the copy is stored; a leftover old item is removed on the next start
        }
    }
}

/// Keychain-backed pin store for the SFTP host key (trust on first use).
public struct KeychainHostKeys: HostKeyStore {
    public init() {}
    public func pinnedKey(host: String, port: Int) throws -> String? {
        do { return try Keychain.hostKey(host: host, port: port) }
        catch { throw HostKeyStoreUnavailable(host: host, detail: error.localizedDescription) }
    }
    public func pin(_ key: String, host: String, port: Int) -> Bool { Keychain.pinHostKey(key, host: host, port: port) }
}
