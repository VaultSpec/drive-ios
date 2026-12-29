import Foundation
import Observation
import VaultSpecDriveCore

/// The open drive: what every screen shares. Lists load in their own views; changes bump `revision` so they reload.
@Observable
final class DriveModel {
    let session: DriveSession
    var storage: Storage?
    var transfers: [Transfer] = []
    /// Goes up after anything changes the tree, so open lists reload.
    var revision = 0
    /// A problem to show over everything.
    var problem: String?
    private let thumbnails = NSCache<NSString, PlatformImage>()

    init(session: DriveSession) {
        self.session = session
        Task { await refreshStorage() }
    }

    /// Whether Drive shows in the Files app (Finder on the Mac).
    private(set) var inFiles = Keychain.filesOn

    var root: Entry? { session.root }

    /// Turns Drive in Files (Finder) on or off. Returns the problem, if any.
    func setInFiles(_ on: Bool) async -> String? {
        defer { inFiles = Keychain.filesOn }
        guard on != Keychain.filesOn else { return nil }
        if on {
            do { try await FilesDomain.add(keys: session.keys) } catch { return describe(error) }
        } else {
            await FilesDomain.remove()
        }
        return nil
    }
    /// While something is moving the app stays open.
    var busy: Bool { transfers.contains { $0.state == .running } }

    func changed() {
        revision += 1
        FilesDomain.signal()
    }

    func refreshStorage() async {
        storage = try? await session.run { try $0.storage() }
    }

    /// Runs a change; on failure the problem shows. Returns whether it worked.
    @discardableResult
    func perform(_ work: @escaping @Sendable (DriveClient) throws -> Void) async -> Bool {
        do {
            try await session.run(work)
            changed()
            return true
        } catch {
            problem = describe(error)
            return false
        }
    }

    // MARK: Uploading

    /// Picked files go into the uploads folder first, then up, chunk by chunk.
    func upload(_ urls: [URL], into folderId: String) {
        for url in urls {
            do {
                let staged = try Transfers.stage(url)
                start(staged: staged, into: folderId)
            } catch {
                problem = "\(url.lastPathComponent) couldn't be read."
            }
        }
    }

    /// Photos and videos arrive as files already copied for us.
    func upload(stagedFile url: URL, named name: String, into folderId: String) {
        do {
            let staged = try Transfers.stage(url, name: name)
            try? FileManager.default.removeItem(at: url)
            start(staged: staged, into: folderId)
        } catch {
            problem = "\(name) couldn't be read."
        }
    }

    private func start(staged: (id: UUID, relative: String, url: URL), into folderId: String) {
        let url = staged.url
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let modified = values?.contentModificationDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        let transfer = Transfer(name: name, upload: true, total: size)
        transfers.append(transfer)
        Task {
            do {
                let thumbnail = await Task.detached { Transfers.thumbnail(url) }.value
                let record = try await session.run {
                    try $0.startUpload(name: name, mediaType: Transfers.mediaType(url), size: size, modifiedMs: modified, parentId: folderId, existingId: nil)
                }
                let pending = Transfers.Pending(id: staged.id, record: record, name: name, file: staged.relative, parentId: folderId, thumbnail: thumbnail)
                Transfers.add(pending)
                await send(pending, transfer)
            } catch {
                Transfers.remove(staged.id)
                transfer.state = .failed(describe(error))
            }
        }
    }

    /// Uploads that stopped last time carry on.
    func resumeUploads() {
        for pending in Transfers.pending() {
            let url = Transfers.folder.appending(path: pending.file)
            guard FileManager.default.fileExists(atPath: url.path) else { Transfers.remove(pending.id); continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let transfer = Transfer(name: pending.name, upload: true, total: size)
            transfers.append(transfer)
            Task { await send(pending, transfer) }
        }
    }

    private func send(_ pending: Transfers.Pending, _ transfer: Transfer) async {
        transfer.pending = pending
        transfer.state = .running
        let path = Transfers.folder.appending(path: pending.file).path
        let bridge = ProgressBridge(transfer)
        do {
            _ = try await session.run { try $0.continueUpload(record: pending.record, path: path, thumbnail: pending.thumbnail, transfer: bridge) }
            Transfers.remove(pending.id)
            transfer.done = transfer.total
            transfer.state = .done
            changed()
            await refreshStorage()
        } catch DriveError.Offline {
            // Kept: it carries on from here next time
            transfer.state = .waiting
        } catch DriveError.Cancelled {
            try? await session.run { try $0.cancelUpload(record: pending.record) }
            Transfers.remove(pending.id)
            transfers.removeAll { $0.id == transfer.id }
        } catch {
            Transfers.remove(pending.id)
            transfer.state = .failed(describe(error))
        }
    }

    /// Tries the waiting ones again (the connection came back, or the person asked).
    func retryWaiting() {
        for transfer in transfers where transfer.state == .waiting {
            guard let pending = transfer.pending else { continue }
            Task { await send(pending, transfer) }
        }
    }

    func clearFinished() {
        transfers.removeAll { if case .failed = $0.state { true } else { $0.state == .done } }
    }

    // MARK: Opening

    /// Downloads and decrypts into a folder of the app's own that's cleared when the app starts, then hands it to Quick Look.
    func open(_ entry: Entry) async -> URL? {
        let dir = Self.openFolder.appending(path: entry.id, directoryHint: .isDirectory)
        let target = dir.appending(path: safeName(entry.name))
        if let revision = entry.revisionId, (try? String(contentsOf: dir.appending(path: ".revision"), encoding: .utf8)) == revision,
           FileManager.default.fileExists(atPath: target.path) {
            return target
        }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = entry.id
        // A copy kept offline opens here without the server, if it's still the current version
        if let copy = Offline.copy(id), copy.revisionId == entry.revisionId || entry.revisionId == nil {
            do {
                try await session.run { try $0.openOffline(id: id, revisionId: copy.revisionId, record: copy.record, dataPath: Offline.dataPath(id), outPath: target.path) }
                try? copy.revisionId.write(to: dir.appending(path: ".revision"), atomically: true, encoding: .utf8)
                return target
            } catch {
                // Damaged or stale: download instead
            }
        }
        let transfer = Transfer(name: entry.name, upload: false, total: entry.size)
        transfers.append(transfer)
        let bridge = ProgressBridge(transfer)
        do {
            _ = try await session.run { try $0.download(id: id, path: target.path, transfer: bridge) }
            try? (entry.revisionId ?? "").write(to: dir.appending(path: ".revision"), atomically: true, encoding: .utf8)
            transfers.removeAll { $0.id == transfer.id }
            return target
        } catch DriveError.Cancelled {
            transfers.removeAll { $0.id == transfer.id }
        } catch {
            transfer.state = .failed(describe(error))
        }
        try? FileManager.default.removeItem(at: dir)
        return nil
    }

    // MARK: Offline

    func isOffline(_ entry: Entry) -> Bool { Offline.copy(entry.id) != nil }

    /// Keeps the current version on this device (still encrypted), or lets it go.
    func setOffline(_ entry: Entry, _ on: Bool) async {
        let id = entry.id
        guard on else { Offline.remove(id); changed(); return }
        let transfer = Transfer(name: entry.name, upload: false, total: entry.size)
        transfers.append(transfer)
        let bridge = ProgressBridge(transfer)
        do {
            let copy = try await session.run { try $0.saveOffline(id: id, dataPath: Offline.dataPath(id), transfer: bridge) }
            Offline.keep(id, Offline.Copy(name: entry.name, revisionId: copy.revisionId, record: copy.record))
            transfers.removeAll { $0.id == transfer.id }
            changed()
        } catch DriveError.Cancelled {
            transfers.removeAll { $0.id == transfer.id }
        } catch {
            transfer.state = .failed(describe(error))
        }
    }

    /// Copies kept offline whose file has changed since get the new version.
    func refreshOffline(_ entries: [Entry]) {
        for entry in entries {
            guard let copy = Offline.copy(entry.id), let revision = entry.revisionId, revision != copy.revisionId,
                  !transfers.contains(where: { $0.name == entry.name && $0.state == .running }) else { continue }
            Task { await setOffline(entry, true) }
        }
    }

    // MARK: Versions

    /// Downloads an older version for Quick Look.
    func open(_ entry: Entry, version: FileVersion) async -> URL? {
        let dir = Self.openFolder.appending(path: "\(entry.id)-\(version.id)", directoryHint: .isDirectory)
        let target = dir.appending(path: safeName(entry.name))
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let transfer = Transfer(name: entry.name, upload: false, total: version.size)
        transfers.append(transfer)
        let bridge = ProgressBridge(transfer)
        let id = entry.id, revision = version.id
        do {
            _ = try await session.run { try $0.downloadVersion(id: id, revisionId: revision, path: target.path, transfer: bridge) }
            transfers.removeAll { $0.id == transfer.id }
            return target
        } catch DriveError.Cancelled {
            transfers.removeAll { $0.id == transfer.id }
        } catch {
            transfer.state = .failed(describe(error))
        }
        try? FileManager.default.removeItem(at: dir)
        return nil
    }

    static var openFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "Open", directoryHint: .isDirectory)
    }

    /// Clears files opened last time (they're decrypted copies).
    static func clearOpened() {
        try? FileManager.default.removeItem(at: openFolder)
    }

    private func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "file\(cleaned)" : cleaned
    }

    // MARK: Thumbnails

    func thumbnail(_ entry: Entry) async -> PlatformImage? {
        guard entry.hasThumbnail, let revision = entry.revisionId else { return nil }
        let key = "\(entry.id):\(revision)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        let id = entry.id
        guard let data = try? await session.run({ try $0.thumbnail(id: id) }), let image = PlatformImage(data: data) else { return nil }
        thumbnails.setObject(image, forKey: key)
        return image
    }
}
