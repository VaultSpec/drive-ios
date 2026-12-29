import SwiftUI
import VaultSpecDriveCore

/// Naming a new folder, or renaming a file or folder.
struct NameSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss
    let naming: Naming
    let folder: Entry
    @State private var name = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "New Folder" : "Rename").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await save() } }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Rename") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { if case .rename(let e) = naming { name = e.name } }
    }

    private var isNew: Bool { if case .newFolder = naming { true } else { false } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() async {
        guard !trimmed.isEmpty, !working else { return }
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

/// Choosing a folder in My files to move things into: double-click to go into a folder, then Move.
struct MoveSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss
    let entries: [Entry]
    @State private var trail: [Entry] = []
    @State private var folders: [Entry]?
    @State private var selected: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entries.count == 1 ? "Move “\(entries[0].name)”" : "Move \(entries.count) items").font(.headline)
            HStack(spacing: 4) {
                Button("My files") { go(to: 0) }.buttonStyle(.link)
                ForEach(Array(trail.enumerated()), id: \.element.id) { i, f in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    Button(f.name) { go(to: i + 1) }.buttonStyle(.link).lineLimit(1)
                }
            }
            .font(.callout)
            List(folders ?? [], id: \.id, selection: $selected) { f in
                Label { Text(f.name) } icon: { Image(platform: Icons.icon(f)).resizable().frame(width: 16, height: 16) }
                    .tag(f.id)
            }
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                if let f = folders?.first(where: { ids.contains($0.id) }) { trail.append(f); Task { await load() } }
            }
            .overlay { if folders == nil { ProgressView() } else if folders?.isEmpty == true { Text("No folders inside").foregroundStyle(.secondary) } }
            .frame(height: 260)
            .border(.separator)
            HStack {
                Text("Double-click a folder to open it.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selected == nil ? "Move Here" : "Move Into Folder") { Task { await move() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || !allowed)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { await load() }
    }

    private var target: Entry? {
        if let selected, let f = folders?.first(where: { $0.id == selected }) { return f }
        return trail.last ?? drive.root
    }

    /// Not into the folder they're already in, nor into themselves.
    private var allowed: Bool {
        guard let target else { return false }
        return !entries.contains { $0.id == target.id || $0.parentId == target.id }
    }

    private func go(to depth: Int) {
        trail = Array(trail.prefix(depth))
        Task { await load() }
    }

    private func load() async {
        folders = nil
        selected = nil
        guard let id = (trail.last ?? drive.root)?.id else { return }
        let moving = Set(entries.map(\.id))
        folders = (try? await drive.session.run { try $0.children(folderId: id) })?
            .filter { $0.folder && !$0.inTrash && !moving.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } ?? []
    }

    private func move() async {
        guard let target else { return }
        working = true
        defer { working = false }
        let ids = entries.map(\.id), parent = target.id
        if await drive.perform({ client in for id in ids { _ = try client.moveTo(id: id, parentId: parent) } }) { dismiss() }
    }
}
