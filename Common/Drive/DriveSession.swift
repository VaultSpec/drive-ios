import Foundation
import os
import VaultSpecAccount
import VaultSpecDriveCore

/// A signed-in drive on this device. The account library signs in and opens the account's "drive" and "mail" product
/// keys; everything after that (keys down the folder tree, names, uploads, downloads, links) happens in the Drive core,
/// the same Rust code as Drive for Android, checked against the web's format. The server only sees ciphertext.
final class DriveSession {
    let client: DriveClient
    let account: Keychain.Account
    /// The drive key then the Mail key: in memory while unlocked; on disk only behind Face ID.
    private(set) var keys: Data
    private let tokens: TokenBridge
    /// My files, once the drive has been reached.
    private(set) var root: Entry?

    private init(account: Keychain.Account, keys: Data, tokens: TokenBridge) throws {
        self.account = account
        self.keys = keys
        self.tokens = tokens
        client = try makeDriveClient(account: account, keys: keys, tokens: tokens)
    }

    /// Runs a core call (they block, doing their own HTTP) away from the main thread.
    func run<T: Sendable>(_ work: @escaping @Sendable (DriveClient) throws -> T) async throws -> T {
        let client = client
        return try await Task.detached(priority: .userInitiated) { try work(client) }.value
    }

    /// Opens the drive (setting it up the first time), then finishes any new keys left waiting after someone was removed.
    func open() async throws {
        root = try await run { try $0.start() }
        let client = client
        Task.detached(priority: .background) { _ = try? client.finishRemovals() }
    }

    /// Locks: the keys leave memory; the session and the Face ID copy stay.
    func forget() {
        keys.resetBytes(in: 0..<keys.count)
    }

    /// Signs this device out: the session ends at Cloud, and everything Drive stored here is erased.
    func signOut(accounts: AccountClient) async {
        if let refresh = Keychain.refreshToken {
            await accounts.signOut(AccountSession(accessToken: tokens.accessToken(), refreshToken: refresh))
        }
        forget()
        await FilesDomain.remove()
        Keychain.eraseAll()
        Transfers.eraseAll()
        Offline.eraseAll()
        DriveModel.clearOpened()
    }

    // MARK: Opening

    /// After sign-in or sign-up: opens the drive and Mail keys (made here the first time), then the drive.
    static func start(_ signedIn: SignedIn, accounts: AccountClient) async throws -> DriveSession {
        var signedIn = signedIn
        func key(_ product: String) async throws -> Data {
            if let k = try accounts.productKey(signedIn, product: product) { return k }
            var fresh = Data(count: 32)
            _ = fresh.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
            try await accounts.setProductKey(signedIn, product: product, key: fresh)
            // The account now lists the new key; later calls see it
            signedIn.account = try await accounts.account(session: signedIn.session)
            return fresh
        }
        let keys = try await key("drive") + key("mail")
        let account = stored(signedIn.account)
        Keychain.refreshToken = signedIn.session.refreshToken
        Keychain.account = account
        if Keychain.filesOn { Keychain.filesKeys = keys }
        let session = try DriveSession(account: account, keys: keys, tokens: TokenBridge(session: signedIn.session, accounts: accounts))
        try await session.open()
        return session
    }

    /// Opening the app again with the keys from Face ID: a fresh session from the stored refresh token.
    static func resume(keys: Data, accounts: AccountClient) async throws -> DriveSession {
        guard Keychain.refreshToken != nil, let known = Keychain.account else { throw SignedOut() }
        let fresh: AccountSession
        do {
            fresh = try await Renewal.renew(accounts: accounts)
        } catch DriveError.SignedOut {
            throw SignedOut()
        }
        let account = (try? await accounts.account(session: fresh)).map(stored) ?? known
        Keychain.account = account
        if Keychain.filesOn { Keychain.filesKeys = keys }
        let session = try DriveSession(account: account, keys: keys, tokens: TokenBridge(session: fresh, accounts: accounts))
        try await session.open()
        return session
    }

    private static func stored(_ a: VaultSpecAccount) -> Keychain.Account {
        let active = a.addresses.filter(\.active).sorted { $0.main && !$1.main }.map { $0.address.lowercased() }
        return Keychain.Account(id: a.id, username: a.username, addresses: active)
    }
}

/// The session ended (or this device was signed out elsewhere): sign in again.
struct SignedOut: Error {}
