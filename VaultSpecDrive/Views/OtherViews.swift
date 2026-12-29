import QuickLook
import SwiftUI
import VaultSpecDriveCore

/// Files and folders other people shared with me.
struct SharedView: View {
    @Environment(DriveModel.self) private var drive
    @State private var shared: [SharedEntry]?
    @State private var problem: String?
    @State private var preview: URL?
    @State private var leaving: SharedEntry?

    var body: some View {
        Group {
            if let shared {
                List(shared, id: \.shareId) { item in
                    Group {
                        if item.entry.folder {
                            NavigationLink(value: item) { EntryRow(entry: item.entry, detail: detail(item)) }
                        } else {
                            Button { Task { preview = await drive.open(item.entry) } } label: { EntryRow(entry: item.entry, detail: detail(item)) }
                                .buttonStyle(.plain)
                        }
                    }
                    .swipeActions { Button("Leave", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { leaving = item } }
                    .contextMenu { Button("Leave", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { leaving = item } }
                }
                .listStyle(.plain)
                .overlay {
                    if shared.isEmpty {
                        ContentUnavailableView("Nothing shared with you", systemImage: "person.2",
                                               description: Text("When someone shares a file or folder with your VaultSpec address, it shows here."))
                    }
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: { Text(problem) } actions: {
                    Button("Try again") { Task { await load() } }.buttonStyle(.glass)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Shared with me")
        .navigationDestination(for: SharedEntry.self) { item in
            FolderView(folder: item.entry, canEdit: item.role == "edit", own: false)
        }
        .refreshable { await load() }
        .task(id: drive.revision) { await load() }
        .quickLookPreview($preview)
        .confirmationDialog("Leave \(leaving?.entry.name ?? "")?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), titleVisibility: .visible) {
            Button("Leave", role: .destructive) {
                guard let id = leaving?.shareId else { return }
                Task { await drive.perform { try $0.leaveShare(shareId: id) } }
            }
        } message: {
            Text("It goes from your list. \(leaving?.from ?? "They") can share it again.")
        }
    }

    private func detail(_ item: SharedEntry) -> String {
        "\(item.from) · \(item.role == "edit" ? "Can edit" : "Can view")"
    }

    private func load() async {
        do {
            shared = try await drive.session.run { try $0.sharedWithMe() }
            problem = nil
        } catch {
            if shared == nil { problem = describe(error) } else { drive.problem = describe(error) }
        }
    }
}

/// Things moved to Trash: restore them, or delete them for good.
struct TrashView: View {
    @Environment(DriveModel.self) private var drive
    @State private var items: [Entry]?
    @State private var problem: String?
    @State private var erasing: Entry?
    @State private var emptying = false

    var body: some View {
        Group {
            if let items {
                List(items, id: \.id) { entry in
                    EntryRow(entry: entry)
                        .swipeActions(edge: .leading) {
                            Button("Restore", systemImage: "arrow.uturn.backward") { Task { await restore(entry) } }.tint(Theme.teal)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete forever", systemImage: "trash.slash", role: .destructive) { erasing = entry }
                        }
                        .contextMenu {
                            Button("Restore", systemImage: "arrow.uturn.backward") { Task { await restore(entry) } }
                            Button("Delete forever", systemImage: "trash.slash", role: .destructive) { erasing = entry }
                        }
                }
                .listStyle(.plain)
                .overlay {
                    if items.isEmpty {
                        ContentUnavailableView("Trash is empty", systemImage: "trash", description: Text("Things you move to Trash wait here until you delete them."))
                    }
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: { Text(problem) } actions: {
                    Button("Try again") { Task { await load() } }.buttonStyle(.glass)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Trash")
        .toolbar {
            if let items, !items.isEmpty {
                ToolbarItem(placement: .primaryAction) { Button("Empty", role: .destructive) { emptying = true } }
            }
        }
        .refreshable { await load() }
        .task(id: drive.revision) { await load() }
        .confirmationDialog("Delete \(erasing?.name ?? "") forever?", isPresented: Binding(get: { erasing != nil }, set: { if !$0 { erasing = nil } }), titleVisibility: .visible) {
            Button("Delete forever", role: .destructive) {
                guard let id = erasing?.id else { return }
                Task { await erase(id) }
            }
        } message: {
            Text("It can't be brought back.")
        }
        .confirmationDialog("Empty Trash?", isPresented: $emptying, titleVisibility: .visible) {
            Button("Delete everything in Trash", role: .destructive) { Task { await empty() } }
        } message: {
            Text("Everything in Trash is deleted for good. It can't be brought back.")
        }
    }

    private func load() async {
        do {
            items = try await drive.session.run { try $0.trashList() }
            problem = nil
        } catch {
            if items == nil { problem = describe(error) } else { drive.problem = describe(error) }
        }
    }

    private func restore(_ entry: Entry) async {
        let id = entry.id
        await drive.perform { try $0.restore(id: id) }
    }

    private func erase(_ id: String) async {
        do {
            drive.storage = try await drive.session.run { try $0.erase(id: id) }
            Offline.remove(id)
            drive.changed()
        } catch {
            drive.problem = describe(error)
        }
    }

    private func empty() async {
        let gone = items?.map(\.id) ?? []
        do {
            drive.storage = try await drive.session.run { try $0.emptyTrash() }
            gone.forEach(Offline.remove)
            drive.changed()
        } catch {
            drive.problem = describe(error)
        }
    }
}

/// Earlier versions of a file: open, bring back, or delete.
struct VersionsSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    @State private var versions: [FileVersion]?
    @State private var preview: URL?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List(versions ?? [], id: \.id) { v in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(when(v)).fontWeight(v.current ? .semibold : .regular)
                        Text([v.current ? "Current" : nil, v.author].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button("Open", systemImage: "eye") { Task { preview = await drive.open(entry, version: v) } }
                        if !v.current {
                            Button("Restore this version", systemImage: "arrow.uturn.backward") { Task { await restore(v) } }
                            Button("Delete", systemImage: "trash", role: .destructive) { Task { await delete(v) } }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                }
            }
            .overlay {
                if versions == nil { ProgressView() }
                if let problem { ContentUnavailableView("Couldn't load versions", systemImage: "exclamationmark.triangle", description: Text(problem)) }
            }
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .quickLookPreview($preview)
            .task { await load() }
        }
    }

    private func when(_ v: FileVersion) -> String {
        guard let at = v.committedAt, let date = try? Date(at, strategy: .iso8601) else { return "Unknown date" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func load() async {
        let id = entry.id
        do {
            versions = try await drive.session.run { try $0.versions(id: id) }
        } catch {
            problem = describe(error)
        }
    }

    private func restore(_ v: FileVersion) async {
        let id = entry.id, rev = v.id
        if await drive.perform({ _ = try $0.restoreVersion(id: id, revisionId: rev) }) { await load() }
    }

    private func delete(_ v: FileVersion) async {
        let rev = v.id
        if await drive.perform({ try $0.deleteVersion(revisionId: rev) }) {
            versions?.removeAll { $0.id == rev }
            await drive.refreshStorage()
        }
    }
}

/// The account: who's signed in, storage, Face ID, links, and signing out.
struct AccountView: View {
    @Environment(AppModel.self) private var app
    @Environment(DriveModel.self) private var drive
    @State private var faceID = Keychain.hasBiometricKeys
    @State private var inFiles = Keychain.filesOn
    @State private var signingOut = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    DriveLogo(size: 48)
                    VStack(alignment: .leading) {
                        Text(drive.session.account.name).font(.headline)
                        if let address = drive.session.account.addresses.first, address != drive.session.account.name {
                            Text(address).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Storage") {
                if let s = drive.storage {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: Double(s.used), total: Double(max(s.limit, 1)))
                        Text("\(s.used.bytes) of \(s.limit.bytes) used").font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let plan = s.plan { LabeledContent("Plan", value: plan.capitalized) }
                } else {
                    ProgressView()
                }
            }
            Section {
                Toggle("Show in the Files app", isOn: $inFiles)
                    .onChange(of: inFiles) { _, on in
                        guard on != Keychain.filesOn else { return }
                        Task {
                            if on {
                                do { try await FilesDomain.add(keys: drive.session.keys) } catch { problem = describe(error); inFiles = false }
                            } else {
                                await FilesDomain.remove()
                            }
                        }
                    }
            } footer: {
                Text("Files opens your Drive in the background, so it keeps its own copy of your keys on this iPhone, even while Drive is locked. Files are still decrypted only on this iPhone.")
            }
            Section {
                NavigationLink("Links", destination: LinksView())
                NavigationLink("Offline files", destination: OfflineView())
            }
            Section {
                if app.canUseFaceID {
                    Toggle("Open with Face ID", isOn: $faceID)
                        .onChange(of: faceID) { _, on in
                            do { try app.useFaceID(on) } catch { problem = describe(error); faceID = Keychain.hasBiometricKeys }
                        }
                }
                Button("Lock now", systemImage: "lock") { app.lock() }
            } footer: {
                Text(faceID ? "Drive locks itself after five minutes away." : "Without Face ID, locking means signing in with your password again.")
            }
            if let problem { Section { Text(problem).foregroundStyle(Theme.danger) } }
            Section {
                Button("Sign out", role: .destructive) { signingOut = true }
            }
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            }
        }
        .navigationTitle("Account")
        .task { await drive.refreshStorage() }
        .confirmationDialog("Sign out of Drive on this iPhone?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
        } message: {
            Text("Offline copies and waiting uploads on this iPhone are removed. Your files stay in your drive.")
        }
    }
}

/// Every link I've made, to see and remove.
struct LinksView: View {
    @Environment(DriveModel.self) private var drive
    @State private var links: [DriveLink]?
    @State private var names: [String: String] = [:]

    var body: some View {
        List {
            ForEach(links ?? [], id: \.id) { link in
                VStack(alignment: .leading, spacing: 3) {
                    Text(names[link.nodeId] ?? "Link").lineLimit(1)
                    Text(link.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .contextMenu {
                    Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.string = link.url }
                }
                .swipeActions {
                    Button("Remove", systemImage: "link.badge.minus", role: .destructive) {
                        let id = link.id
                        Task { if await drive.perform({ try $0.removeLink(linkId: id) }) { links?.removeAll { $0.id == id } } }
                    }
                }
            }
        }
        .overlay {
            if links == nil { ProgressView() }
            else if links?.isEmpty == true { ContentUnavailableView("No links", systemImage: "link", description: Text("Links you make to share files show here.")) }
        }
        .navigationTitle("Links")
        .task {
            let all = (try? await drive.session.run { try $0.links() }) ?? []
            links = all
            for link in all {
                let id = link.nodeId
                if let e = try? await drive.session.run({ try $0.entry(id: id) }) { names[id] = e.name }
            }
        }
    }
}

/// Files kept on this iPhone.
struct OfflineView: View {
    @Environment(DriveModel.self) private var drive
    @State private var copies: [(id: String, copy: Offline.Copy)] = []

    var body: some View {
        List {
            ForEach(copies, id: \.id) { item in
                Label(item.copy.name, systemImage: "arrow.down.circle.fill")
                    .swipeActions {
                        Button("Remove", systemImage: "icloud.slash", role: .destructive) {
                            Offline.remove(item.id)
                            load()
                        }
                    }
            }
        }
        .overlay {
            if copies.isEmpty {
                ContentUnavailableView("No offline files", systemImage: "arrow.down.circle",
                                       description: Text("Choose Keep offline on a file to open it without a connection. It stays encrypted on this iPhone."))
            }
        }
        .navigationTitle("Offline files")
        .onAppear(perform: load)
    }

    private func load() {
        copies = Offline.all().map { ($0.key, $0.value) }.sorted { $0.copy.name.localizedStandardCompare($1.copy.name) == .orderedAscending }
    }
}
