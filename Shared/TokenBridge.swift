import Foundation
import os
import VaultSpecAccount
import VaultSpecDriveCore

/// The core asks for the access token on its own threads; renewing goes through the account library.
/// Cloud rotates refresh tokens and each works once. The app and its Files extension share one session, so renewing
/// happens under a lock both hold in turn (a file lock in the shared folder), always with the newest token stored.
nonisolated final class TokenBridge: Tokens, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<AccountSession>
    private let accounts: AccountClient

    init(session: AccountSession, accounts: AccountClient) {
        state = OSAllocatedUnfairLock(initialState: session)
        self.accounts = accounts
    }

    func accessToken() -> String { state.withLock { $0.accessToken } }

    func renew() throws -> String {
        let used = accessToken()
        let fresh = try Renewal.renew(accounts: accounts, unless: used)
        state.withLock { $0 = fresh }
        return fresh.accessToken
    }
}

/// Renewing the session, one at a time across the app and its extension.
nonisolated enum Renewal {
    /// The access token from the last renewal anywhere, so a second caller waiting on the lock takes it instead of
    /// renewing again.
    private static var latestAccess: String? {
        get { Keychain.read(shared: "access").flatMap { String(data: $0, encoding: .utf8) } }
        set { if let newValue { Keychain.write(shared: "access", Data(newValue.utf8)) } else { Keychain.delete(shared: "access") } }
    }

    /// Renews (unless someone else already did since `unless` was handed out) and stores the new refresh token.
    static func renew(accounts: AccountClient, unless used: String?) throws -> AccountSession {
        try locked {
            guard let refresh = Keychain.refreshToken else { throw DriveError.SignedOut }
            if let used, let latest = latestAccess, latest != used {
                return AccountSession(accessToken: latest, refreshToken: refresh)
            }
            let fresh = try wait { try await accounts.refresh(AccountSession(accessToken: "", refreshToken: refresh)) }
            Keychain.refreshToken = fresh.refreshToken
            latestAccess = fresh.accessToken
            return fresh
        }
    }

    /// The async version for the app's own start-up.
    static func renew(accounts: AccountClient) async throws -> AccountSession {
        try await Task.detached(priority: .userInitiated) { try renew(accounts: accounts, unless: nil) }.value
    }

    private static func locked<T>(_ body: () throws -> T) throws -> T {
        let fd = open(Keychain.sharedFolder.appending(path: "session.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return try body() }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    /// Runs the account library's async call from the core's (blocking) thread.
    private static func wait(_ call: @escaping @Sendable () async throws -> AccountSession) throws -> AccountSession {
        let result = OSAllocatedUnfairLock<Result<AccountSession, Error>?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let outcome: Result<AccountSession, Error>
            do { outcome = .success(try await call()) } catch { outcome = .failure(error) }
            result.withLock { $0 = outcome }
            done.signal()
        }
        done.wait()
        switch result.withLock({ $0 })! {
        case .success(let fresh): return fresh
        case .failure(AccountClientError.server(status: 401, _, _)): throw DriveError.SignedOut
        case .failure(AccountClientError.offline): throw DriveError.Offline(reason: "Can't reach VaultSpec.")
        case .failure: throw DriveError.Failed(reason: "The session couldn't be renewed. Try again.")
        }
    }
}

/// Opens a drive client for the signed-in account. The keys: the drive key then the Mail key.
nonisolated func makeDriveClient(account: Keychain.Account, keys: Data, tokens: Tokens) throws -> DriveClient {
    try DriveClient(driveUrl: Servers.drive, mailUrl: Servers.mail, webUrl: Servers.web, accountId: account.id,
                    addresses: account.addresses, driveKey: Data(keys.prefix(32)), mailKey: Data(keys.suffix(32)), tokens: tokens)
}

/// The core's public link (SwiftUI has a `Link` of its own).
typealias DriveLink = VaultSpecDriveCore.Link

extension Entry: @retroactive Identifiable {}
