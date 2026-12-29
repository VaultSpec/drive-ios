import AppKit
import FileProvider
import UniformTypeIdentifiers
import VaultSpecDriveCore

/// VaultSpec Drive in Finder: the DriveFiles extension puts the drive in Finder's sidebar under Locations, with files
/// downloaded and decrypted on this Mac when something opens them.
enum Finder {
    /// Opens the drive's folder in a Finder window.
    static func reveal() async {
        guard Keychain.filesOn, let manager = NSFileProviderManager(for: FilesDomain.domain),
              let url = try? await manager.getUserVisibleURL(for: .rootContainer) else { return }
        NSWorkspace.shared.open(url)
    }

    /// While Drive is open it asks Finder to look for changes now and then, so files changed elsewhere (the web, a phone,
    /// someone sharing a folder) show without waiting.
    static func keepFresh() -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                FilesDomain.signal()
            }
        }
    }
}

/// Finder's icon for a kind of file, or its folder icon.
enum Icons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(_ entry: Entry) -> NSImage {
        let type: UTType = entry.folder ? .folder
            : entry.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data
        if let image = cache.object(forKey: type.identifier as NSString) { return image }
        let image = NSWorkspace.shared.icon(for: type)
        cache.setObject(image, forKey: type.identifier as NSString)
        return image
    }
}

extension DriveModel {
    /// Files and folders from Finder (dragged in, or picked): folders are made in the drive and filled, file by file.
    func upload(tree urls: [URL], into folderId: String) {
        Task {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                await uploadOne(url, into: folderId)
            }
        }
    }

    private func uploadOne(_ url: URL, into folderId: String) async {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard isFolder else { upload([url], into: folderId); return }
        let name = url.lastPathComponent
        do {
            let folder = try await session.run { try $0.folderNamed(parentId: folderId, name: name) }
            changed()
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
            for child in inside { await uploadOne(child, into: folder.id) }
        } catch {
            problem = "\(name) couldn't be made in your drive: \(describe(error))"
        }
    }

    /// Downloads a file into Downloads, decrypted, and shows it in Finder.
    func saveToDownloads(_ entry: Entry) async {
        guard let opened = await open(entry) else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = opened.deletingPathExtension().lastPathComponent, ext = opened.pathExtension
        var target = downloads.appending(path: opened.lastPathComponent)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = downloads.appending(path: ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        do {
            try FileManager.default.copyItem(at: opened, to: target)
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch {
            problem = "\(entry.name) couldn't be saved in Downloads."
        }
    }

    /// Opens a file in the app that opens its kind (a decrypted copy, cleared when Drive next starts).
    func openInApp(_ entry: Entry) async {
        guard let url = await open(entry) else { return }
        NSWorkspace.shared.open(url)
    }
}
