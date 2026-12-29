import AppKit
import SwiftUI

/// VaultSpec Drive for Mac: one window for the drive, a menu bar item for transfers and Finder, and Settings. Files are
/// encrypted and decrypted on this Mac by the same Rust core as the iPhone and Android apps.
@main
struct DriveMacApp: App {
    @State private var app = AppModel()
    @NSApplicationDelegateAdaptor private var delegate: MacDelegate

    var body: some Scene {
        Window("VaultSpec Drive", id: "main") {
            MainWindow()
                .environment(app)
                .tint(Theme.accent)
                .onAppear {
                    app.launch()
                    delegate.app = app
                }
        }
        .defaultSize(width: 1040, height: 660)
        .windowToolbarStyle(.unified)
        .commands { DriveCommands(app: app) }

        Settings {
            SettingsView()
                .environment(app)
                .tint(Theme.accent)
        }

        MenuBarExtra {
            MenuBarView()
                .environment(app)
                .tint(Theme.accent)
        } label: {
            Image("MenuBarIcon")
        }
        .menuBarExtraStyle(.window)
    }
}

/// What the Mac does around the window: locking with the screen, checking Finder when the app comes back, and staying
/// in the menu bar when the window closes.
final class MacDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppModel?
    private var watchers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        let lock: @Sendable (Notification) -> Void = { [weak self] _ in Task { @MainActor in self?.app?.screenLocked() } }
        watchers.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: lock))
        watchers.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: lock))
        watchers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                                                            queue: .main, using: lock))
        watchers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in FilesDomain.signal() }
        })
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app, case .open(let drive) = app.stage, drive.busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit while files are moving?"
        alert.informativeText = "Uploads carry on from where they stopped next time you open Drive. Downloads start again."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}

extension AppModel {
    /// The screen locked or the Mac went to sleep: Drive locks too, when Touch ID (or the Mac's password) opens it again.
    func screenLocked() {
        guard UserDefaults.standard.object(forKey: "lockWithScreen") as? Bool ?? true, Keychain.hasBiometricKeys,
              case .open(let drive) = stage, !drive.busy else { return }
        lock()
    }
}

/// The menu bar's File and View items.
struct DriveCommands: Commands {
    let app: AppModel
    @FocusedValue(\.folderActions) private var folder

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Folder") { folder?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(folder?.canEdit != true)
            Button("Upload Files…") { folder?.upload() }
                .keyboardShortcut("u")
                .disabled(folder?.canEdit != true)
            Divider()
            Button("Show in Finder") { Task { await Finder.reveal() } }
                .disabled(!Keychain.filesOn)
        }
        CommandGroup(after: .sidebar) {
            Button("Reload") { folder?.reload() }
                .keyboardShortcut("r")
                .disabled(folder == nil)
        }
        CommandGroup(replacing: .appTermination) {
            Button("Lock VaultSpec Drive") { app.lock() }
                .keyboardShortcut("l", modifiers: [.command, .control])
                .disabled(!app.isOpen)
            Button("Quit VaultSpec Drive") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

extension AppModel {
    var isOpen: Bool { if case .open = stage { true } else { false } }
    var drive: DriveModel? { if case .open(let d) = stage { d } else { nil } }
}

/// The folder in front, for the menu bar's commands.
struct FolderActions {
    var canEdit: Bool
    var newFolder: () -> Void
    var upload: () -> Void
    var reload: () -> Void
}

extension FocusedValues {
    @Entry var folderActions: FolderActions?
}
