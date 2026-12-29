import SwiftUI
import VaultSpecDriveCore

struct MainWindow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            switch app.stage {
            case .starting: Color.clear
            case .signIn: SignInView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked: LockedView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .open(let drive): DriveWindow().environment(drive)
            }
        }
        .frame(minWidth: 760, minHeight: 500)
    }
}

/// The places in the sidebar.
enum Place: Hashable {
    case files, shared, links, trash
}

/// The open drive: the sidebar, and the place chosen in it.
struct DriveWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(DriveModel.self) private var drive
    @State private var place: Place? = .files
    @State private var path: [Opened] = []
    @State private var fresh: Task<Void, Never>?

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $place) {
                Section("VaultSpec Drive") {
                    Label("My files", systemImage: "folder").tag(Place.files)
                    Label("Shared with me", systemImage: "person.2").tag(Place.shared)
                    Label("Links", systemImage: "link").tag(Place.links)
                    Label("Trash", systemImage: "trash").tag(Place.trash)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) { StorageFooter() }
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    switch place ?? .files {
                    case .files:
                        if let root = drive.root { FolderTable(folder: root, title: "My files", path: $path) }
                    case .shared: SharedTable(path: $path)
                    case .links: LinksTable()
                    case .trash: TrashTable()
                    }
                }
                .navigationDestination(for: Opened.self) { opened in
                    FolderTable(folder: opened.folder, canEdit: opened.canEdit, own: opened.own, path: $path)
                }
            }
        }
        .onChange(of: place) { path = [] }
        .toolbar {
            ToolbarItem(placement: .status) { TransfersButton() }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { drive.problem != nil }, set: { if !$0 { drive.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(drive.problem ?? "")
        }
        .alert("Open Drive with \(Device.unlock)?", isPresented: $app.offerFaceID) {
            Button("Use \(Device.unlock)") { try? app.useFaceID(true) }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Your Drive keys stay on this Mac, locked behind \(Device.unlock), so you won't need your VaultSpec password and a code each time.")
        }
        .onAppear {
            DriveModel.clearOpened()
            fresh = Finder.keepFresh()
        }
        .onDisappear { fresh?.cancel() }
    }
}

/// A folder opened from a list: mine, or someone else's with their role.
struct Opened: Hashable {
    let folder: Entry
    var canEdit = true
    var own = true

    static func == (a: Opened, b: Opened) -> Bool { a.folder.id == b.folder.id }
    func hash(into hasher: inout Hasher) { hasher.combine(folder.id) }
}

/// Storage used, under the sidebar.
struct StorageFooter: View {
    @Environment(DriveModel.self) private var drive

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let s = drive.storage {
                ProgressView(value: Double(s.used), total: Double(max(s.limit, 1)))
                    .controlSize(.small)
                Text("\(s.used.bytes) of \(s.limit.bytes)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if drive.inFiles {
                Button("Show in Finder", systemImage: "folder") { Task { await Finder.reveal() } }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
