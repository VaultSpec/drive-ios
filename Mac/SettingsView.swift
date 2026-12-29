import SwiftUI

/// Settings: Finder, locking, and the account.
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let drive = app.drive {
                TabView {
                    Tab("General", systemImage: "gearshape") { GeneralSettings() }
                    Tab("Account", systemImage: "person.crop.circle") { AccountSettings() }
                }
                .environment(drive)
            } else {
                ContentUnavailableView("Open VaultSpec Drive first", systemImage: "lock",
                                       description: Text("Settings show once you've signed in or unlocked Drive."))
            }
        }
        .frame(width: 520, height: 400)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(DriveModel.self) private var drive
    @State private var unlock = Keychain.hasBiometricKeys
    @State private var inFinder = Keychain.filesOn
    @State private var working = false
    @State private var problem: String?
    @AppStorage("lockWithScreen") private var lockWithScreen = true

    var body: some View {
        Form {
            Section {
                Toggle("Show VaultSpec Drive in Finder", isOn: $inFinder)
                    .disabled(working)
                    .onChange(of: inFinder) { _, on in
                        guard on != drive.inFiles else { return }
                        working = true
                        Task {
                            problem = await drive.setInFiles(on)
                            inFinder = drive.inFiles
                            working = false
                        }
                    }
                if drive.inFiles {
                    Button("Show in Finder") { Task { await Finder.reveal() } }
                }
            } footer: {
                Text("Finder opens your drive in the background, so it keeps its own copy of your keys on this Mac, even while Drive is locked. Files are still decrypted only on this Mac.")
            }
            Section {
                if app.canUseFaceID {
                    Toggle("Open with \(Device.unlock)", isOn: $unlock)
                        .onChange(of: unlock) { _, on in
                            do { try app.useFaceID(on) } catch { problem = describe(error); unlock = Keychain.hasBiometricKeys }
                        }
                    Toggle("Lock when the screen locks or the Mac sleeps", isOn: $lockWithScreen)
                        .disabled(!unlock)
                }
                Button("Lock Now") { app.lock() }
            } footer: {
                Text(unlock ? "Locking keeps your keys behind \(Device.unlock)." : "Without \(Device.unlock), locking means signing in with your VaultSpec password again.")
            }
            if let problem { Section { Text(problem).foregroundStyle(Theme.danger) } }
        }
        .formStyle(.grouped)
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(DriveModel.self) private var drive
    @State private var signingOut = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    DriveLogo(size: 40)
                    VStack(alignment: .leading) {
                        Text(drive.session.account.name).font(.headline)
                        if let address = drive.session.account.addresses.first, address != drive.session.account.name {
                            Text(address).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Storage") {
                if let s = drive.storage {
                    ProgressView(value: Double(s.used), total: Double(max(s.limit, 1)))
                    LabeledContent("Used", value: "\(s.used.bytes) of \(s.limit.bytes)")
                    if let plan = s.plan { LabeledContent("Plan", value: plan.capitalized) }
                } else {
                    ProgressView()
                }
            }
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                Button("Sign Out…", role: .destructive) { signingOut = true }
            }
        }
        .formStyle(.grouped)
        .task { await drive.refreshStorage() }
        .confirmationDialog("Sign out of Drive on this Mac?", isPresented: $signingOut) {
            Button("Sign Out", role: .destructive) { Task { await app.signOut() } }
        } message: {
            Text("Drive leaves Finder, and waiting uploads on this Mac are removed. Your files stay in your drive.")
        }
    }
}
