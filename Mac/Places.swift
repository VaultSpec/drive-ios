import QuickLook
import SwiftUI
import VaultSpecDriveCore

/// Files and folders other people shared with me.
struct SharedTable: View {
    @Environment(DriveModel.self) private var drive
    @Binding var path: [Opened]
    @State private var shared: [SharedEntry]?
    @State private var problem: String?
    @State private var selection = Set<String>()
    @State private var preview: URL?
    @State private var leaving: SharedEntry?

    var body: some View {
        Group {
            if let shared {
                Table(shared, selection: $selection) {
                    TableColumn("Name") { item in NameCell(entry: item.entry) }.width(min: 200, ideal: 340)
                    TableColumn("Shared by") { item in Text(item.from).foregroundStyle(.secondary) }
                    TableColumn("Access") { item in Text(item.role == "edit" ? "Can edit" : "Can view").foregroundStyle(.secondary) }
                        .width(ideal: 90)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let item = items(ids).first {
                        Button("Open") { open(item) }
                        if !item.entry.folder { Button("Download") { Task { await drive.saveToDownloads(item.entry) } } }
                        Divider()
                        Button("Leave…") { leaving = item }
                    }
                } primaryAction: { ids in
                    if let item = items(ids).first { open(item) }
                }
                .onKeyPress(.space) {
                    guard let item = items(selection).first, !item.entry.folder else { return .ignored }
                    Task { preview = await drive.open(item.entry) }
                    return .handled
                }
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
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Shared with me")
        .task(id: drive.revision) { await load() }
        .quickLookPreview($preview)
        .confirmationDialog("Leave “\(leaving?.entry.name ?? "")”?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } })) {
            Button("Leave", role: .destructive) {
                guard let id = leaving?.shareId else { return }
                Task { await drive.perform { try $0.leaveShare(shareId: id) } }
            }
        } message: {
            Text("It goes from your list. \(leaving?.from ?? "They") can share it again.")
        }
    }

    private func items(_ ids: Set<String>) -> [SharedEntry] { (shared ?? []).filter { ids.contains($0.shareId) } }

    private func open(_ item: SharedEntry) {
        if item.entry.folder {
            path.append(Opened(folder: item.entry, canEdit: item.role == "edit", own: false))
        } else {
            Task { await drive.openInApp(item.entry) }
        }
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

extension SharedEntry: @retroactive Identifiable {
    public var id: String { shareId }
}

/// Things in Trash: put them back, or delete them for good.
struct TrashTable: View {
    @Environment(DriveModel.self) private var drive
    @State private var items: [Row]?
    @State private var problem: String?
    @State private var selection = Set<String>()
    @State private var erasing: [Entry] = []
    @State private var emptying = false

    var body: some View {
        Group {
            if let items {
                Table(items, selection: $selection) {
                    TableColumn("Name") { row in NameCell(entry: row.entry) }.width(min: 200, ideal: 360)
                    TableColumn("Date Modified") { row in
                        Text(row.modified == .distantPast ? "--" : row.modified.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                    TableColumn("Size") { row in Text(row.entry.folder ? "--" : row.entry.size.bytes).foregroundStyle(.secondary) }.width(ideal: 80)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    let chosen = entries(ids)
                    if !chosen.isEmpty {
                        Button("Put Back") { Task { await restore(chosen) } }
                        Divider()
                        Button("Delete Immediately…") { erasing = chosen }
                    }
                }
                .onDeleteCommand { erasing = entries(selection) }
                .overlay {
                    if items.isEmpty {
                        ContentUnavailableView("Trash is empty", systemImage: "trash", description: Text("Things you move to Trash wait here until you delete them."))
                    }
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: { Text(problem) } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Trash")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Put Back", systemImage: "arrow.uturn.backward") { let chosen = entries(selection); Task { await restore(chosen) } }
                    .disabled(selection.isEmpty)
                Button("Empty Trash…", systemImage: "trash.slash") { emptying = true }
                    .disabled(items?.isEmpty ?? true)
            }
        }
        .task(id: drive.revision) { await load() }
        .confirmationDialog(erasing.count == 1 ? "Delete “\(erasing[0].name)” immediately?" : "Delete \(erasing.count) items immediately?",
                            isPresented: Binding(get: { !erasing.isEmpty }, set: { if !$0 { erasing = [] } })) {
            Button("Delete", role: .destructive) {
                let ids = erasing.map(\.id)
                Task { await erase(ids) }
            }
        } message: {
            Text("You can't undo this.")
        }
        .confirmationDialog("Empty Trash?", isPresented: $emptying) {
            Button("Empty Trash", role: .destructive) { Task { await empty() } }
        } message: {
            Text("Everything in Trash is deleted for good. You can't undo this.")
        }
    }

    private func entries(_ ids: Set<String>) -> [Entry] { (items ?? []).filter { ids.contains($0.id) }.map(\.entry) }

    private func load() async {
        do {
            items = try await drive.session.run { try $0.trashList() }.map(Row.init)
            selection.formIntersection(items?.map(\.id) ?? [])
            problem = nil
        } catch {
            if items == nil { problem = describe(error) } else { drive.problem = describe(error) }
        }
    }

    private func restore(_ chosen: [Entry]) async {
        let ids = chosen.map(\.id)
        await drive.perform { client in for id in ids { try client.restore(id: id) } }
    }

    private func erase(_ ids: [String]) async {
        do {
            for id in ids {
                drive.storage = try await drive.session.run { try $0.erase(id: id) }
                Offline.remove(id)
            }
        } catch {
            drive.problem = describe(error)
        }
        drive.changed()
    }

    private func empty() async {
        let gone = items?.map(\.id) ?? []
        do {
            drive.storage = try await drive.session.run { try $0.emptyTrash() }
            gone.forEach(Offline.remove)
        } catch {
            drive.problem = describe(error)
        }
        drive.changed()
    }
}

/// Every link I've made: copy, change, or remove.
struct LinksTable: View {
    @Environment(DriveModel.self) private var drive
    @State private var links: [DriveLink]?
    @State private var names: [String: String] = [:]
    @State private var selection = Set<String>()
    @State private var sharing: Entry?

    var body: some View {
        Group {
            if let links {
                Table(links, selection: $selection) {
                    TableColumn("Name") { link in Text(names[link.nodeId] ?? "…").lineLimit(1) }.width(min: 160, ideal: 240)
                    TableColumn("Link") { link in Text(link.url).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    TableColumn("Opened") { link in
                        Text(link.maxDownloads.map { "\(link.downloads) of \($0)" } ?? "\(link.downloads)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .width(ideal: 70)
                    TableColumn("Expires") { link in Text(Expiry(link.expiresAt).label).foregroundStyle(.secondary) }.width(ideal: 90)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let link = links.first(where: { ids.contains($0.id) }) {
                        Button("Copy Link") { Device.copy(link.url) }
                        Button("Sharing Options…") { Task { await openSharing(link) } }
                        Divider()
                        Button("Remove Link") { Task { await remove(link) } }
                    }
                } primaryAction: { ids in
                    if let link = links.first(where: { ids.contains($0.id) }) { Device.copy(link.url) }
                }
                .overlay {
                    if links.isEmpty {
                        ContentUnavailableView("No links", systemImage: "link", description: Text("Links you make to share files show here."))
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Links")
        .sheet(item: $sharing) { ShareSheet(entry: $0) }
        .task(id: drive.revision) { await load() }
    }

    private func load() async {
        let all = (try? await drive.session.run { try $0.links() }) ?? []
        links = all
        for link in all where names[link.nodeId] == nil {
            let id = link.nodeId
            if let e = try? await drive.session.run({ try $0.entry(id: id) }) { names[id] = e.name }
        }
    }

    private func openSharing(_ link: DriveLink) async {
        let id = link.nodeId
        do { sharing = try await drive.session.run { try $0.entry(id: id) } } catch { drive.problem = describe(error) }
    }

    private func remove(_ link: DriveLink) async {
        let id = link.id
        if await drive.perform({ try $0.removeLink(linkId: id) }) { links?.removeAll { $0.id == id } }
    }
}

extension DriveLink: @retroactive Identifiable {}
