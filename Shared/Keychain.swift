import Foundation
import LocalAuthentication
import Security

/// What Drive keeps on this device, in the Keychain: the session's refresh token, who is signed in, and (only when Face ID
/// is on) the drive and Mail keys behind Face ID (Touch ID on the Mac). Nothing here leaves the device or goes into backups. The app and its
/// Files extension share these items (one Keychain access group).
nonisolated enum Keychain {
    private static let service = "com.vaultspec.drive"

    /// Who is signed in: enough to show the Locked screen and to open the drive without a connection.
    struct Account: Codable, Sendable, Equatable {
        var id: String
        var username: String?
        /// Active addresses, the main one first.
        var addresses: [String]

        var name: String { username ?? addresses.first ?? "" }
    }

    // MARK: Plain items (open while the device is unlocked)

    static var refreshToken: String? {
        get { read("refresh").flatMap { String(data: $0, encoding: .utf8) } }
        set { if let newValue { write("refresh", Data(newValue.utf8)) } else { delete("refresh") } }
    }

    static var account: Account? {
        get { read("account").flatMap { try? JSONDecoder().decode(Account.self, from: $0) } }
        set { if let newValue, let data = try? JSONEncoder().encode(newValue) { write("account", data) } else { delete("account") } }
    }

    #if os(macOS)
    static let group = "K5KR26N33M.com.vaultspec.drive"
    #else
    static let group = "group.com.vaultspec.drive"
    #endif

    /// The folder the app and its Files extension share.
    static var sharedFolder: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    // MARK: The keys for the Files app

    /// Whether Drive shows in the Files app.
    static var filesOn: Bool { read("files-keys") != nil }

    /// Only when the person turns on Drive in the Files app: a copy of the keys the extension can open without Face ID
    /// (Files opens documents in the background), kept on this device after it's first unlocked.
    static var filesKeys: Data? {
        get { read("files-keys").flatMap { $0.count == 64 ? $0 : nil } }
        set { if let newValue { write("files-keys", newValue) } else { delete("files-keys") } }
    }

    // MARK: The keys, behind Face ID

    /// Whether the keys are stored behind Face ID (checked without asking for it).
    static var hasBiometricKeys: Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = base("keys")
        query[kSecUseAuthenticationContext as String] = context
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// Stores the 64 bytes of keys so that only Face ID (with the same faces enrolled) opens them.
    static func storeBiometricKeys(_ keys: Data) throws {
        var error: Unmanaged<CFError>?
        #if os(macOS)
        // Touch ID, or the Mac's password on a Mac without it
        let flags: SecAccessControlCreateFlags = .userPresence
        #else
        let flags: SecAccessControlCreateFlags = .biometryCurrentSet
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, flags, &error) else {
            throw KeychainError.failed(errSecParam)
        }
        delete("keys")
        var query = base("keys")
        query[kSecValueData as String] = keys
        query[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.failed(status) }
    }

    /// Asks for Face ID, then returns the keys. Call it off the main thread: it waits for the person.
    static func biometricKeys(reason: String) throws -> Data {
        let context = LAContext()
        context.localizedReason = reason
        var query = base("keys")
        query[kSecReturnData as String] = true
        query[kSecUseAuthenticationContext as String] = context
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            guard let data = out as? Data, data.count == 64 else { throw KeychainError.failed(status) }
            return data
        case errSecUserCanceled, errSecAuthFailed: throw KeychainError.cancelled
        case errSecItemNotFound: throw KeychainError.gone
        default: throw KeychainError.failed(status)
        }
    }

    static func removeBiometricKeys() { delete("keys") }

    /// Signing out: everything Drive stored here.
    static func eraseAll() {
        for key in ["refresh", "access", "account", "keys", "files-keys"] { delete(key) }
    }

    // MARK: -

    private static func base(_ key: String) -> [String: Any] {
        // The data protection keychain on the Mac too (as on the iPhone): shared by access group, never the login keychain
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
         kSecUseDataProtectionKeychain as String: true]
    }

    static func read(shared key: String) -> Data? { read(key) }
    static func write(shared key: String, _ data: Data) { write(key, data) }
    static func delete(shared key: String) { delete(key) }

    private static func read(_ key: String) -> Data? {
        var query = base(key)
        query[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    private static func write(_ key: String, _ data: Data) {
        let query = base(key)
        let update = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func delete(_ key: String) {
        SecItemDelete(base(key) as CFDictionary)
    }
}

nonisolated enum KeychainError: Error {
    case cancelled
    /// Face ID changed (faces added or removed): the keys behind it are gone.
    case gone
    case failed(OSStatus)
}
