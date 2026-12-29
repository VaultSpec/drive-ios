import SwiftUI

/// Signed in, keys behind Face ID: open with a glance, or start over with the password.
struct LockedView: View {
    @Environment(AppModel.self) private var app
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            DriveLogo(size: 80)
            Text("VaultSpec Drive").font(.title.bold())
            if let name = Keychain.account?.name { Text(name).foregroundStyle(.secondary) }
            Spacer()
            if let problem { Text(problem).font(.callout).foregroundStyle(Theme.danger).multilineTextAlignment(.center) }
            Button { Task { await unlock() } } label: {
                Label("Open with \(Device.unlock)", systemImage: Device.unlockSymbol).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large).disabled(working)
            Button("Sign in with password") {
                Keychain.removeBiometricKeys()
                app.stage = .signIn
            }
            .disabled(working)
        }
        .padding(24)
        .frame(maxWidth: 440)
        .overlay { if working { ProgressView().controlSize(.large) } }
        .task { await unlock() }
    }

    private func unlock() async {
        guard !working else { return }
        working = true
        defer { working = false }
        problem = nil
        do {
            try await app.unlock()
        } catch KeychainError.cancelled {
            // They can tap the button again
        } catch KeychainError.gone {
            Keychain.removeBiometricKeys()
            app.stage = .signIn
        } catch {
            problem = describe(error)
        }
    }
}
