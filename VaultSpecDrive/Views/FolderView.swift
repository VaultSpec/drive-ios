import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import VaultSpecDriveCore

/// One folder: its files and folders, folders first. Tap to open; long-press or swipe for the rest.
struct FolderView: View {
    @Environment(DriveModel.self) private var drive
    let folder: Entry
    var title: String? = nil
    /// Someone else's folder, shared with a role: only editors may change it.
    var canEdit = true
    /// My own files (not a folder someone shared with me): only these can be shared on.
    var own = true

    @State private var entries: [Entry]?
    @State private var problem: String?
    @State private var search = ""
    @State private var importing = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var naming: Naming?
    @State private var moving: Entry?
    @State private var sharing: Entry?
    @State private var versions: Entry?
    @State private var preview: URL?

    var body: some View {
        list
            .navigationTitle(title ?? folder.name)
            .navigationDestination(for: Entry.self) { FolderView(folder: $0, canEdit: canEdit, own: own) }
            .searchable(text: $search, prompt: "Search this folder")
            .refreshable { await load() }
            .task(id: drive.revision) { await load() }
            .toolbar { if canEdit { addMenu } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { drive.upload(urls, into: folder.id) }
            }
            .photosPicker(isPresented: $pickingPhotos, selection: $photos, matching: .any(of: [.images, .videos]), photoLibrary: .shared())
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                Task { await uploadPhotos(items) }
            }
            .sheet(item: $naming) { NameSheet(naming: $0, folder: folder) }
            .sheet(item: $moving) { MoveSheet(entry: $0) }
            .sheet(item: $sharing) { ShareSheet(entry: $0) }
            .sheet(item: $versions) { VersionsSheet(entry: $0) }
            .quickLookPreview($preview)
    }

    @ViewBuilder private var list: some View {
        if let entries {
            let shown = search.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
            List {
                ForEach(shown, id: \.id) { entry in
                    row(entry)
                }
            }
            .listStyle(.plain)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing here yet", systemImage: "folder")
                    } description: {
                        Text(canEdit ? "Add files with the + button. They're encrypted on this iPhone first." : "This folder is empty.")
                    }
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        } else if let problem {
            ContentUnavailableView {
                Label("Couldn't open this folder", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try again") { Task { await load() } }.buttonStyle(.glass)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func row(_ entry: Entry) -> some View {
        Group {
            if entry.folder {
                NavigationLink(value: entry) { EntryRow(entry: entry) }
            } else {
                Button { Task { preview = await drive.open(entry) } } label: { EntryRow(entry: entry) }
                    .buttonStyle(.plain)
            }
        }
        .contextMenu { actions(entry) }
        .swipeActions(edge: .trailing) {
            if canEdit {
                Button("Trash", systemImage: "trash", role: .destructive) { Task { await trash(entry) } }
            }
        }
        .swipeActions(edge: .leading) {
            if own {
                Button("Share", systemImage: "person.badge.plus") { sharing = entry }.tint(Theme.teal)
            }
        }
    }

    @ViewBuilder private func actions(_ entry: Entry) -> some View {
        if !entry.folder {
            Button("Open", systemImage: "eye") { Task { preview = await drive.open(entry) } }
            if drive.isOffline(entry) {
                Button("Remove offline copy", systemImage: "icloud.slash") { Task { await drive.setOffline(entry, false) } }
            } else {
                Button("Keep offline", systemImage: "arrow.down.circle") { Task { await drive.setOffline(entry, true) } }
            }
        }
        if own {
            Button("Share", systemImage: "person.badge.plus") { sharing = entry }
        }
        if canEdit {
            Button("Rename", systemImage: "pencil") { naming = .rename(entry) }
            if own { Button("Move", systemImage: "folder") { moving = entry } }
            if !entry.folder && own {
                Button("Versions", systemImage: "clock.arrow.circlepath") { versions = entry }
            }
            Divider()
            Button("Move to Trash", systemImage: "trash", role: .destructive) { Task { await trash(entry) } }
        }
    }

    private var addMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Upload files", systemImage: "doc.badge.plus") { importing = true }
                Button("Photos and videos", systemImage: "photo.on.rectangle") { pickingPhotos = true }
                Button("New folder", systemImage: "folder.badge.plus") { naming = .newFolder }
            } label: {
                Label("Add", systemImage: "plus")
            }
        }
    }

    private func load() async {
        let id = folder.id
        do {
            let all = try await drive.session.run { try $0.children(folderId: id) }
            entries = all.filter { !$0.inTrash }.sorted {
                $0.folder != $1.folder ? $0.folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            problem = nil
            drive.refreshOffline(all)
        } catch {
            if entries == nil { problem = describe(error) } else { drive.problem = describe(error) }
        }
    }

    private func trash(_ entry: Entry) async {
        let id = entry.id
        entries?.removeAll { $0.id == id }
        await drive.perform { _ = try $0.trash(id: id) }
    }

    /// Photos come out of the library as files; HEIC and videos keep their format.
    private func uploadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            do {
                guard let picked = try await item.loadTransferable(type: PickedMedia.self) else { continue }
                drive.upload(stagedFile: picked.url, named: picked.url.lastPathComponent, into: folder.id)
            } catch {
                drive.problem = "A photo couldn't be read from your library."
            }
        }
    }
}

/// A photo or video from the library, copied out as a file.
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let dir = FileManager.default.temporaryDirectory.appending(path: "Picked-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dir.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: target)
            return PickedMedia(url: target)
        }
    }
}

/// One file or folder in a list: its picture (or kind), name, and size and date.
struct EntryRow: View {
    @Environment(DriveModel.self) private var drive
    let entry: Entry
    var detail: String? = nil
    @State private var image: UIImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: Kind(entry).symbol)
                        .font(.title2)
                        .foregroundStyle(entry.folder ? Theme.accent : .secondary)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).lineLimit(1)
                HStack(spacing: 4) {
                    if !entry.folder && drive.isOffline(entry) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("Kept offline")
                    }
                    Text(detail ?? summary).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .task(id: entry.revisionId) { image = await drive.thumbnail(entry) }
    }

    private var summary: String {
        let date = (entry.modifiedMs ?? entry.updatedMs).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000).formatted(.relative(presentation: .named)) }
        if entry.folder { return date ?? "Folder" }
        return [entry.size.bytes, date].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What kind of thing a file is, from its type: for its symbol.
struct Kind {
    let symbol: String

    init(_ entry: Entry) {
        if entry.folder { symbol = "folder.fill"; return }
        let type = entry.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (entry.name as NSString).pathExtension)
        guard let type else { symbol = "doc"; return }
        symbol = switch true {
        case type.conforms(to: .image): "photo"
        case type.conforms(to: .movie) || type.conforms(to: .video): "film"
        case type.conforms(to: .audio): "waveform"
        case type.conforms(to: .pdf): "doc.richtext"
        case type.conforms(to: .archive): "doc.zipper"
        case type.conforms(to: .spreadsheet): "tablecells"
        case type.conforms(to: .presentation): "rectangle.on.rectangle"
        case type.conforms(to: .sourceCode): "chevron.left.forwardslash.chevron.right"
        case type.conforms(to: .text): "doc.text"
        default: "doc"
        }
    }
}

/// Naming a new folder, or renaming.
enum Naming: Identifiable {
    case newFolder
    case rename(Entry)
    var id: String { if case .rename(let e) = self { e.id } else { "new" } }
}

struct NameSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss
    let naming: Naming
    let folder: Entry
    @State private var name = ""
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).focused($focused).onSubmit { Task { await save() } }
            }
            .navigationTitle(isNew ? "New folder" : "Rename")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Create" : "Save") { Task { await save() } }.disabled(trimmed.isEmpty || working)
                }
            }
            .onAppear {
                if case .rename(let e) = naming { name = e.name }
                focused = true
            }
        }
        .presentationDetents([.height(200)])
    }

    private var isNew: Bool { if case .newFolder = naming { true } else { false } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() async {
        guard !trimmed.isEmpty else { return }
        working = true
        defer { working = false }
        let newName = trimmed
        let ok: Bool
        switch naming {
        case .newFolder:
            let parent = folder.id
            ok = await drive.perform { _ = try $0.createFolder(parentId: parent, name: newName) }
        case .rename(let e):
            let id = e.id
            ok = newName == e.name ? true : await drive.perform { _ = try $0.rename(id: id, name: newName) }
        }
        if ok { dismiss() }
    }
}

/// Choosing a folder to move something into, starting from My files.
struct MoveSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss
    let entry: Entry

    var body: some View {
        NavigationStack {
            if let root = drive.root {
                FolderPicker(folder: root, title: "My files", moving: entry) { target in
                    let id = entry.id
                    if await drive.perform({ _ = try $0.moveTo(id: id, parentId: target.id) }) { dismiss() }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            }
        }
    }
}

struct FolderPicker: View {
    @Environment(DriveModel.self) private var drive
    let folder: Entry
    var title: String? = nil
    let moving: Entry
    let choose: (Entry) async -> Void
    @State private var folders: [Entry]?

    var body: some View {
        List(folders ?? [], id: \.id) { f in
            NavigationLink(value: f) { EntryRow(entry: f) }
        }
        .overlay { if folders == nil { ProgressView() } }
        .navigationTitle(title ?? folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Entry.self) { FolderPicker(folder: $0, moving: moving, choose: choose) }
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button("Move here") { Task { await choose(folder) } }
                    .buttonStyle(.glassProminent)
                    .disabled(folder.id == moving.parentId || folder.id == moving.id)
            }
        }
        .task {
            let id = folder.id
            let moving = moving.id
            // The thing being moved can't go inside itself
            folders = (try? await drive.session.run { try $0.children(folderId: id) })?
                .filter { $0.folder && !$0.inTrash && $0.id != moving }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } ?? []
        }
    }
}
