import SwiftUI
import VaultSpecDriveCore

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
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .quickLookPreview($preview)
            .task { await load() }
        }
        .macSheet(width: 460, height: 420)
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
