import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import VaultSpecDriveCore

/// A file or folder as a table row, with what the columns sort by.
nonisolated struct Row: Identifiable {
    let entry: Entry
    var id: String { entry.id }
    var name: String { entry.name }
    var modified: Date { (entry.modifiedMs ?? entry.updatedMs).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) } ?? .distantPast }
    var size: Int64 { entry.folder ? -1 : entry.size }
    var kind: String {
        if entry.folder { return "Folder" }
        let type = entry.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (entry.name as NSString).pathExtension)
        return type?.localizedDescription ?? "Document"
    }
}

/// One folder as a Finder-style table. Double-click opens, Space previews, Delete moves to Trash; files dragged in from
/// Finder are encrypted and uploaded here (or into the folder they're dropped on), and files dragged out are decrypted.
struct FolderTable: View {
    @Environment(DriveModel.self) private var drive
    let folder: Entry
    var title: String? = nil
    var canEdit = true
    var own = true
    @Binding var path: [Opened]

    @State private var rows: [Row]?
    @State private var problem: String?
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\Row.name, comparator: .localizedStandard)]
    @State private var search = ""
    @State private var importing = false
    @State private var naming: Naming?
    @State private var moving: [Entry]?
    @State private var sharing: Entry?
    @State private var versions: Entry?
    @State private var preview: URL?
    @State private var targeted = false
    @AppStorage("finderOffered") private var finderOffered = false

    var body: some View {
        content
            .navigationTitle(title ?? folder.name)
            .searchable(text: $search, placement: .toolbar, prompt: "Search this folder")
            .task(id: drive.revision) { await load() }
            .toolbar { toolbar }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { drive.upload(tree: urls, into: folder.id) }
            }
            .sheet(item: $naming) { NameSheet(naming: $0, folder: folder) }
            .sheet(item: Binding(get: { moving.map(Moving.init) }, set: { moving = $0?.entries })) { MoveSheet(entries: $0.entries) }
            .sheet(item: $sharing) { ShareSheet(entry: $0) }
            .sheet(item: $versions) { VersionsSheet(entry: $0) }
            .quickLookPreview($preview)
            .focusedSceneValue(\.folderActions, FolderActions(canEdit: canEdit, newFolder: { naming = .newFolder },
                                                              upload: { importing = true }, reload: { Task { await load() } }))
            .safeAreaInset(edge: .top, spacing: 0) {
                if own, title != nil, !drive.inFiles, !finderOffered { FinderBanner { finderOffered = true } }
            }
    }

    @ViewBuilder private var content: some View {
        if let rows {
            let sorted = (search.isEmpty ? rows : rows.filter { $0.name.localizedCaseInsensitiveContains(search) }).sorted(using: sortOrder)
            // Folders first, as in Finder's default, each part in the chosen order
            let shown = sorted.filter(\.entry.folder) + sorted.filter { !$0.entry.folder }
            table(shown)
                .overlay {
                    if rows.isEmpty {
                        ContentUnavailableView {
                            Label("Nothing here yet", systemImage: "folder")
                        } description: {
                            Text(canEdit ? "Drag files here, or choose Upload. They're encrypted on this Mac first." : "This folder is empty.")
                        }
                    } else if shown.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                }
                .overlay {
                    if targeted { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 3).padding(4).allowsHitTesting(false) }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard canEdit else { return false }
                    drive.upload(tree: urls, into: folder.id)
                    return true
                } isTargeted: { targeted = $0 && canEdit }
        } else if let problem {
            ContentUnavailableView {
                Label("Couldn't open this folder", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await load() } }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func table(_ shown: [Row]) -> some View {
        Table(of: Row.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                NameCell(entry: row.entry)
            }
            .width(min: 200, ideal: 360)
            TableColumn("Date Modified", value: \.modified) { row in
                Text(row.modified == .distantPast ? "--" : row.modified.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 170)
            TableColumn("Size", value: \.size) { row in
                Text(row.entry.folder ? "--" : row.entry.size.bytes).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 60, ideal: 80)
            TableColumn("Kind", value: \.kind) { row in
                Text(row.kind).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 130)
        } rows: {
            ForEach(shown) { row in
                if row.entry.folder {
                    TableRow(row)
                        .dropDestination(for: URL.self) { urls in
                            if canEdit { drive.upload(tree: urls, into: row.id) }
                        }
                } else {
                    TableRow(row)
                        .draggable(DraggedFile(entry: row.entry, drive: drive))
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            menu(entries(ids))
        } primaryAction: { ids in
            if let entry = entries(ids).first { open(entry) }
        }
        .onKeyPress(.space) {
            guard let entry = entries(selection).first(where: { !$0.folder }) else { return .ignored }
            if preview != nil { preview = nil } else { Task { preview = await drive.open(entry) } }
            return .handled
        }
        .onDeleteCommand {
            guard canEdit else { return }
            let chosen = entries(selection)
            Task { await trash(chosen) }
        }
    }

    @ViewBuilder private func menu(_ chosen: [Entry]) -> some View {
        if chosen.isEmpty {
            if canEdit {
                Button("New Folder") { naming = .newFolder }
                Button("Upload Files…") { importing = true }
            }
        } else {
            let one = chosen.count == 1 ? chosen[0] : nil
            if let one {
                Button("Open") { open(one) }
                if !one.folder {
                    Button("Quick Look") { Task { preview = await drive.open(one) } }
                    Button("Download") { Task { await drive.saveToDownloads(one) } }
                }
                Divider()
                if own { Button("Share…") { sharing = one } }
                if canEdit { Button("Rename…") { naming = .rename(one) } }
                if canEdit, own, !one.folder { Button("Versions…") { versions = one } }
            }
            if canEdit, own { Button("Move…") { moving = chosen } }
            if canEdit {
                Divider()
                Button(chosen.count == 1 ? "Move to Trash" : "Move \(chosen.count) Items to Trash") { Task { await trash(chosen) } }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if canEdit {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Folder", systemImage: "folder.badge.plus") { naming = .newFolder }
                    .help("New Folder (⇧⌘N)")
                Button("Upload", systemImage: "square.and.arrow.up") { importing = true }
                    .help("Upload Files (⌘U)")
            }
        }
        if own {
            ToolbarItem(placement: .primaryAction) {
                Button("Share", systemImage: "person.crop.circle.badge.plus") { sharing = entries(selection).first }
                    .help("Share the selected item")
                    .disabled(selection.count != 1)
            }
        }
    }

    private func entries(_ ids: Set<String>) -> [Entry] {
        (rows ?? []).filter { ids.contains($0.id) }.map(\.entry)
    }

    private func open(_ entry: Entry) {
        if entry.folder {
            path.append(Opened(folder: entry, canEdit: canEdit, own: own))
        } else {
            Task { await drive.openInApp(entry) }
        }
    }

    private func load() async {
        let id = folder.id
        do {
            let all = try await drive.session.run { try $0.children(folderId: id) }
            rows = all.filter { !$0.inTrash }.map(Row.init)
            selection.formIntersection(rows?.map(\.id) ?? [])
            problem = nil
        } catch {
            if rows == nil { problem = describe(error) } else { drive.problem = describe(error) }
        }
    }

    private func trash(_ chosen: [Entry]) async {
        let ids = chosen.map(\.id)
        guard !ids.isEmpty else { return }
        rows?.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        await drive.perform { client in for id in ids { _ = try client.trash(id: id) } }
    }
}

/// The name column: Finder's icon for the kind (or the file's own thumbnail), then the name.
struct NameCell: View {
    @Environment(DriveModel.self) private var drive
    let entry: Entry
    @State private var thumbnail: PlatformImage?

    var body: some View {
        HStack(spacing: 8) {
            Image(platform: thumbnail ?? Icons.icon(entry))
                .resizable().scaledToFit()
                .frame(width: 18, height: 18)
                .clipShape(.rect(cornerRadius: thumbnail == nil ? 0 : 3))
            Text(entry.name).lineLimit(1).truncationMode(.middle)
        }
        .task(id: entry.revisionId) { thumbnail = await drive.thumbnail(entry) }
    }
}

/// A file dragged out to Finder or another app: decrypted on this Mac when it's dropped.
nonisolated struct DraggedFile: Transferable {
    let entry: Entry
    let drive: DriveModel

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { dragged in
            guard let url = await dragged.drive.open(dragged.entry) else { throw CocoaError(.fileReadUnknown) }
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.entry.name }
    }
}

/// Offers Finder once, at the top of My files.
struct FinderBanner: View {
    @Environment(DriveModel.self) private var drive
    let dismiss: () -> Void
    @State private var working = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "macwindow.on.rectangle").font(.title2).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add VaultSpec Drive to Finder").font(.headline)
                Text("Your drive shows in Finder's sidebar, and files open in any app. They're still decrypted only on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Not Now", action: dismiss)
            Button("Add to Finder") {
                working = true
                Task {
                    if let problem = await drive.setInFiles(true) { drive.problem = problem } else { dismiss(); await Finder.reveal() }
                    working = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(working)
        }
        .padding(12)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Items being moved, for the sheet.
struct Moving: Identifiable {
    let entries: [Entry]
    var id: String { entries.map(\.id).joined(separator: ",") }
}

/// Naming a new folder, or renaming.
enum Naming: Identifiable {
    case newFolder
    case rename(Entry)
    var id: String { if case .rename(let e) = self { e.id } else { "new" } }
}
