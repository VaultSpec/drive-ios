import LocalAuthentication
import Observation
import SwiftUI
import VaultSpecAccount

/// Where the app is: signing in, locked behind Face ID (Touch ID on the Mac), or open.
@Observable
final class AppModel {
    enum Stage {
        case starting
        case signIn
        case locked
        case open(DriveModel)
    }

    var stage: Stage = .starting
    /// After signing in on a phone with Face ID: offer to use it next time.
    var offerFaceID = false
    let accounts = AccountClient(baseURL: Servers.cloud, app: "drive", device: Device.platform)
    private var leftAt: Date?

    var canUseFaceID: Bool { LAContext().canEvaluatePolicy(Device.policy, error: nil) }

    func launch() {
        guard case .starting = stage else { return }
        if Keychain.account != nil, Keychain.refreshToken != nil, Keychain.hasBiometricKeys {
            stage = .locked
        } else {
            stage = .signIn
        }
    }

    /// Face ID opens the keys; then a fresh session and the drive.
    func unlock() async throws {
        let keys = try await Task.detached(priority: .userInitiated) { try Keychain.biometricKeys(reason: "open your files") }.value
        do {
            open(try await DriveSession.resume(keys: keys, accounts: accounts))
        } catch is SignedOut {
            Keychain.eraseAll()
            stage = .signIn
            throw SignedOut()
        }
    }

    func signedIn(_ signedIn: SignedIn) async throws {
        let session = try await DriveSession.start(signedIn, accounts: accounts)
        open(session)
        if canUseFaceID, !Keychain.hasBiometricKeys { offerFaceID = true }
    }

    private func open(_ session: DriveSession) {
        let model = DriveModel(session: session)
        stage = .open(model)
        model.resumeUploads()
    }

    func useFaceID(_ on: Bool) throws {
        if on {
            guard case .open(let model) = stage else { return }
            try Keychain.storeBiometricKeys(model.session.keys)
        } else {
            Keychain.removeBiometricKeys()
        }
    }

    /// Locks now: the keys leave memory. Without Face ID that means signing in again.
    func lock() {
        if case .open(let model) = stage { model.session.forget() }
        stage = Keychain.hasBiometricKeys ? .locked : .signIn
    }

    func signOut() async {
        if case .open(let model) = stage { await model.session.signOut(accounts: accounts) } else { await FilesDomain.remove(); Keychain.eraseAll(); Transfers.eraseAll(); Offline.eraseAll() }
        stage = .signIn
    }

    /// Locks after five minutes away, when Face ID can open it again (without it, locking would mean the password each time).
    func phase(_ phase: ScenePhase) {
        switch phase {
        case .background: leftAt = .now
        case .active:
            FilesDomain.signal()
            if let leftAt, Date.now.timeIntervalSince(leftAt) > 300, Keychain.hasBiometricKeys, case .open(let model) = stage, !model.busy {
                lock()
            }
            leftAt = nil
        default: break
        }
    }
}
