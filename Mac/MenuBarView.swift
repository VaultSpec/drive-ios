import AppKit
import SwiftUI

/// The menu bar item: who's signed in, storage, what's moving, and the way to the window and Finder.
struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                DriveLogo(size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("VaultSpec Drive").font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            if let drive = app.drive {
                OpenDriveMenu().environment(drive)
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                item(app.isOpen ? "Open VaultSpec Drive" : app.stage.isLocked ? "Unlock VaultSpec Drive…" : "Sign In…", "macwindow") { show() }
                if app.drive?.inFiles == true {
                    item("Show in Finder", "folder") { Task { await Finder.reveal() } }
                }
                if app.isOpen {
                    item("Lock", "lock") { app.lock() }
                }
                SettingsLink {
                    Label("Settings…", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(MenuRowStyle())
                item("Quit VaultSpec Drive", "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { app.launch() }
    }

    private var subtitle: String {
        switch app.stage {
        case .open(let drive): drive.session.account.name
        case .locked: "Locked"
        default: "Not signed in"
        }
    }

    private func item(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(MenuRowStyle())
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// Storage and transfers, while the drive is open.
private struct OpenDriveMenu: View {
    @Environment(DriveModel.self) private var drive

    var body: some View {
        if let s = drive.storage {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(s.used), total: Double(max(s.limit, 1))).controlSize(.small)
                Text("\(s.used.bytes) of \(s.limit.bytes) used").font(.caption).foregroundStyle(.secondary)
            }
        }
        if !drive.transfers.isEmpty {
            Divider()
            TransfersSummary()
            TransfersList(limit: 5).padding(.horizontal, -14)
        }
    }
}

/// A menu-like row: highlighted under the pointer.
struct MenuRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(hovering || configuration.isPressed ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            .onHover { hovering = $0 }
    }
}

extension AppModel.Stage {
    var isLocked: Bool { if case .locked = self { true } else { false } }
}
