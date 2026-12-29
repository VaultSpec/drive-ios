import SwiftUI
import VaultSpecDriveCore

/// The open drive: My files, Shared with me, Trash, and the account.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(DriveModel.self) private var drive

    var body: some View {
        @Bindable var app = app
        @Bindable var drive = drive
        TabView {
            Tab("My files", systemImage: "folder") {
                NavigationStack {
                    if let root = drive.root { FolderView(folder: root, title: "My files") }
                }
            }
            Tab("Shared", systemImage: "person.2") {
                NavigationStack { SharedView() }
            }
            Tab("Trash", systemImage: "trash") {
                NavigationStack { TrashView() }
            }
            Tab("Account", systemImage: "person.crop.circle") {
                NavigationStack { AccountView() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            if !drive.transfers.isEmpty { TransfersStrip() }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { drive.problem != nil }, set: { if !$0 { drive.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(drive.problem ?? "")
        }
        .alert("Open Drive with Face ID?", isPresented: $app.offerFaceID) {
            Button("Use Face ID") { try? app.useFaceID(true) }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Your Drive keys stay on this iPhone, locked behind Face ID, so you won't need your password each time.")
        }
        .onAppear { DriveModel.clearOpened() }
    }
}

/// Uploads and downloads in progress, above the tab bar.
struct TransfersStrip: View {
    @Environment(DriveModel.self) private var drive
    @State private var showing = false

    var body: some View {
        let running = drive.transfers.filter { $0.state == .running }
        let waiting = drive.transfers.filter { $0.state == .waiting }.count
        let failed = drive.transfers.filter { if case .failed = $0.state { true } else { false } }.count
        Button { showing = true } label: {
            HStack(spacing: 12) {
                if let first = running.first {
                    ProgressView(value: first.fraction).progressViewStyle(.circular).controlSize(.small)
                    Text(running.count == 1 ? first.name : "\(running.count) transfers")
                        .lineLimit(1)
                } else if waiting > 0 {
                    Image(systemName: "wifi.slash")
                    Text(waiting == 1 ? "1 upload waiting" : "\(waiting) uploads waiting")
                } else if failed > 0 {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                    Text(failed == 1 ? "1 transfer failed" : "\(failed) transfers failed")
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Done")
                }
                Spacer()
            }
            .font(.subheadline)
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) { TransfersSheet() }
    }
}

struct TransfersSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(drive.transfers) { t in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: t.upload ? "arrow.up" : "arrow.down").foregroundStyle(.secondary)
                        Text(t.name).lineLimit(1)
                        Spacer()
                        if t.state == .running {
                            Button("Stop", systemImage: "xmark.circle.fill") { t.cancel.withLock { $0 = true } }
                                .labelStyle(.iconOnly).foregroundStyle(.secondary).buttonStyle(.plain)
                        }
                    }
                    switch t.state {
                    case .running:
                        ProgressView(value: t.fraction)
                        Text("\(t.done.bytes) of \(t.total.bytes)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    case .waiting: Text("Waiting for a connection").font(.caption).foregroundStyle(.secondary)
                    case .done: Text("Done").font(.caption).foregroundStyle(.secondary)
                    case .failed(let why): Text(why).font(.caption).foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Transfers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    if drive.transfers.contains(where: { $0.state == .waiting }) { Button("Try again") { drive.retryWaiting() } }
                    Spacer()
                    Button("Clear finished") { drive.clearFinished() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
