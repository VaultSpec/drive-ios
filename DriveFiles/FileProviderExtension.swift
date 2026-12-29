import FileProvider
import os
import UniformTypeIdentifiers
import VaultSpecAccount
import VaultSpecDriveCore

/// VaultSpec Drive in the Files app (Finder on the Mac). Every file is decrypted here, on the device, by the same core as the app; the keys
/// come from the copy the app keeps for Files (only while the person has Drive turned on in Files).
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension, @unchecked Sendable {
    let domain: NSFileProviderDomain
    private let opened = OSAllocatedUnfairLock<(client: DriveClient, root: Entry)?>(initialState: nil)
    private let opening = NSLock()
    let queue = DispatchQueue(label: "com.vaultspec.drive.files", qos: .userInitiated, attributes: .concurrent)

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
    }

    func invalidate() {}

    #if os(macOS)
    static let platform = "mac"
    #else
    static let platform = "ios"
    #endif

    /// The drive, opened on first use with the session and keys the app shared.
    func drive() throws -> (client: DriveClient, root: Entry) {
        opening.lock()
        defer { opening.unlock() }
        if let open = opened.withLock({ $0 }) { return open }
        guard let account = Keychain.account, let keys = Keychain.filesKeys, Keychain.refreshToken != nil else {
            throw NSFileProviderError(.notAuthenticated)
        }
        let accounts = AccountClient(baseURL: Servers.cloud, app: "drive", device: Self.platform)
        // No access token yet: the first call renews (or takes the app's latest)
        let tokens = TokenBridge(session: AccountSession(accessToken: "", refreshToken: ""), accounts: accounts)
        let client = try makeDriveClient(account: account, keys: keys, tokens: tokens)
        let root = try client.start()
        opened.withLock { $0 = (client, root) }
        return (client, root)
    }

    func id(_ identifier: NSFileProviderItemIdentifier, root: Entry) -> String {
        identifier == .rootContainer ? root.id : identifier.rawValue
    }

    /// Runs off the caller's thread; problems become the errors Files understands.
    private func run<T>(_ done: @escaping (T?, Error?) -> Void, _ work: @escaping (DriveClient, Entry) throws -> T) -> Progress {
        let done = Unchecked(done), work = Unchecked(work)
        queue.async {
            do {
                let (client, root) = try self.drive()
                done.value(try work.value(client, root), nil)
            } catch {
                done.value(nil, fileProviderError(error))
            }
        }
        return Progress()
    }

    // MARK: Items

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        run(completionHandler) { client, root in
            switch identifier {
            case .rootContainer: return Item(root, root: root.id)
            case .trashContainer, .workingSet: throw NSFileProviderError(.noSuchItem)
            default: return Item(try client.entry(id: identifier.rawValue), root: root.id)
            }
        }
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest, completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let done = Unchecked(completionHandler)
        queue.async {
            do {
                let (client, root) = try self.drive()
                let target = try self.temporaryFile()
                let fetched = try client.download(id: self.id(itemIdentifier, root: root), path: target.path, transfer: Reporter(progress))
                done.value(target, Item(fetched, root: root.id), nil)
            } catch {
                done.value(nil, nil, fileProviderError(error))
            }
        }
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let done = Unchecked(completionHandler)
        let template = Unchecked(itemTemplate)
        queue.async {
            do {
                let (client, root) = try self.drive()
                let t = template.value
                guard t.parentItemIdentifier != .trashContainer else { throw NSFileProviderError(.noSuchItem) }
                let parent = self.id(t.parentItemIdentifier, root: root)
                let made: Entry
                if t.contentType?.conforms(to: .folder) == true || t.contentType?.conforms(to: .directory) == true {
                    made = options.contains(.mayAlreadyExist)
                        ? try client.folderNamed(parentId: parent, name: t.filename)
                        : try client.createFolder(parentId: parent, name: t.filename)
                } else {
                    let source = try url ?? self.emptyFile()
                    made = try client.upload(path: source.path, name: t.filename, mediaType: mediaType(t.filename, t.contentType),
                                             modifiedMs: (t.contentModificationDate ?? nil).map { Int64($0.timeIntervalSince1970 * 1000) },
                                             parentId: parent, existingId: nil, thumbnail: nil, transfer: Reporter(progress))
                }
                done.value(Item(made, root: root.id), [], false, nil)
            } catch {
                done.value(nil, [], false, fileProviderError(error))
            }
        }
        return progress
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let done = Unchecked(completionHandler)
        let changed = Unchecked(item)
        queue.async {
            do {
                let (client, root) = try self.drive()
                let item = changed.value
                let id = self.id(item.itemIdentifier, root: root)
                var entry = try client.entry(id: id)
                if changedFields.contains(.contents), let url = newContents {
                    entry = try client.upload(path: url.path, name: entry.name, mediaType: mediaType(item.filename, item.contentType),
                                              modifiedMs: (item.contentModificationDate ?? nil).map { Int64($0.timeIntervalSince1970 * 1000) },
                                              parentId: nil, existingId: id, thumbnail: nil, transfer: Reporter(progress))
                }
                if changedFields.contains(.parentItemIdentifier) {
                    if item.parentItemIdentifier == .trashContainer {
                        if !entry.inTrash { _ = try client.trash(id: id) }
                    } else {
                        if entry.inTrash { try client.restore(id: id) }
                        let parent = self.id(item.parentItemIdentifier, root: root)
                        if parent != entry.parentId { _ = try client.moveTo(id: id, parentId: parent) }
                    }
                    entry = try client.entry(id: id)
                }
                if changedFields.contains(.filename), item.filename != entry.name {
                    entry = try client.rename(id: id, name: item.filename)
                }
                done.value(Item(entry, root: root.id), [], false, nil)
            } catch {
                done.value(nil, [], false, fileProviderError(error))
            }
        }
        return progress
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        let done = Unchecked(completionHandler)
        queue.async {
            do {
                let (client, root) = try self.drive()
                let id = self.id(identifier, root: root)
                guard id != root.id else { throw NSFileProviderError(.deletionRejected) }
                // Deleting for good: it goes through Trash first, as in the app
                if let entry = try? client.entry(id: id), !entry.inTrash { _ = try client.trash(id: id) }
                _ = try client.erase(id: id)
                done.value(nil)
            } catch DriveError.Server(status: 404, _, _) {
                done.value(nil)
            } catch {
                done.value(fileProviderError(error))
            }
        }
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(container: containerItemIdentifier, files: self)
    }

    // MARK: -

    private func temporaryFile() throws -> URL {
        let dir = try NSFileProviderManager(for: domain)?.temporaryDirectoryURL() ?? FileManager.default.temporaryDirectory
        return dir.appending(path: UUID().uuidString)
    }

    private func emptyFile() throws -> URL {
        let url = try temporaryFile()
        try Data().write(to: url)
        return url
    }
}

/// A Drive entry as Files sees it.
final class Item: NSObject, NSFileProviderItem, @unchecked Sendable {
    let entry: Entry
    let rootId: String

    init(_ entry: Entry, root: String) {
        self.entry = entry
        rootId = root
    }

    var itemIdentifier: NSFileProviderItemIdentifier { entry.id == rootId ? .rootContainer : NSFileProviderItemIdentifier(entry.id) }

    var parentItemIdentifier: NSFileProviderItemIdentifier {
        if entry.id == rootId { return .rootContainer }
        if entry.inTrash { return .trashContainer }
        guard let parent = entry.parentId, parent != rootId else { return .rootContainer }
        return NSFileProviderItemIdentifier(parent)
    }

    var filename: String { entry.id == rootId ? "VaultSpec Drive" : entry.name }

    var contentType: UTType {
        if entry.folder { return .folder }
        return entry.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data
    }

    var documentSize: NSNumber? { entry.folder ? nil : NSNumber(value: entry.size) }

    var contentModificationDate: Date? {
        (entry.modifiedMs ?? entry.updatedMs).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    var capabilities: NSFileProviderItemCapabilities {
        if entry.id == rootId { return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems] }
        var c: NSFileProviderItemCapabilities = [.allowsReading, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting]
        c.insert(entry.folder ? [.allowsContentEnumerating, .allowsAddingSubItems] : .allowsWriting)
        return c
    }

    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data((entry.revisionId ?? entry.id).utf8),
                                  metadataVersion: Data(Item.metadata(entry).utf8))
    }

    static func metadata(_ e: Entry) -> String {
        "\(e.name)|\(e.parentId ?? "")|\(e.inTrash)|\(e.updatedMs ?? 0)|\(e.revisionId ?? "")"
    }
}

/// Lists a folder (or Trash). Changes reach Files through the working set: the app signals it after anything changes.
final class Enumerator: NSObject, NSFileProviderEnumerator, @unchecked Sendable {
    let container: NSFileProviderItemIdentifier
    let files: FileProviderExtension

    init(container: NSFileProviderItemIdentifier, files: FileProviderExtension) {
        self.container = container
        self.files = files
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let observer = Unchecked(observer)
        files.queue.async { [self] in
            do {
                let (client, root) = try files.drive()
                let entries: [Entry]
                switch container {
                case .workingSet: entries = []
                case .trashContainer: entries = try client.trashList()
                default: entries = try client.children(folderId: files.id(container, root: root)).filter { !$0.inTrash }
                }
                if container != .workingSet { Snapshot.record(folder: key(root), entries) }
                observer.value.didEnumerate(entries.map { Item($0, root: root.id) })
                observer.value.finishEnumerating(upTo: nil)
            } catch {
                observer.value.finishEnumeratingWithError(fileProviderError(error))
            }
        }
    }

    /// The working set's changes: each folder Files has listed is listed again and compared with what Files was told.
    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        let observer = Unchecked(observer)
        files.queue.async { [self] in
            guard container == .workingSet else {
                observer.value.finishEnumeratingChanges(upTo: anchor, moreComing: false)
                return
            }
            do {
                let (client, root) = try files.drive()
                var updated: [Item] = []
                var deleted: [NSFileProviderItemIdentifier] = []
                for (folder, known) in Snapshot.folders() {
                    let now: [Entry]
                    do {
                        now = folder == "trash" ? try client.trashList() : try client.children(folderId: folder).filter { !$0.inTrash }
                    } catch DriveError.Server(status: 404, _, _) {
                        deleted += known.keys.map { NSFileProviderItemIdentifier($0) }
                        Snapshot.forget(folder: folder)
                        continue
                    }
                    let ids = Set(now.map(\.id))
                    updated += now.filter { known[$0.id] != Item.metadata($0) }.map { Item($0, root: root.id) }
                    deleted += known.keys.filter { !ids.contains($0) }.map { NSFileProviderItemIdentifier($0) }
                    Snapshot.record(folder: folder, now)
                }
                if !updated.isEmpty { observer.value.didUpdate(updated) }
                if !deleted.isEmpty { observer.value.didDeleteItems(withIdentifiers: deleted) }
                observer.value.finishEnumeratingChanges(upTo: Snapshot.bump(), moreComing: false)
            } catch {
                observer.value.finishEnumeratingWithError(fileProviderError(error))
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(Snapshot.anchor())
    }

    private func key(_ root: Entry) -> String {
        switch container {
        case .trashContainer: "trash"
        case .rootContainer: root.id
        default: container.rawValue
        }
    }
}

/// What Files has been told about each folder it has listed, to work out changes. Stored in the shared folder.
nonisolated enum Snapshot {
    private struct State: Codable {
        var anchor = 0
        var folders: [String: [String: String]] = [:]
    }

    private static let lock = NSLock()
    private static var file: URL { Keychain.sharedFolder.appending(path: "files-snapshot.json") }

    private static func load() -> State {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private static func save(_ s: State) {
        try? JSONEncoder().encode(s).write(to: file, options: .atomic)
    }

    static func record(folder: String, _ entries: [Entry]) {
        lock.withLock {
            var s = load()
            s.folders[folder] = Dictionary(entries.map { ($0.id, Item.metadata($0)) }, uniquingKeysWith: { a, _ in a })
            // Only the most recently listed folders are watched
            if s.folders.count > 60, let drop = s.folders.keys.first(where: { $0 != folder }) { s.folders[drop] = nil }
            save(s)
        }
    }

    static func forget(folder: String) { lock.withLock { var s = load(); s.folders[folder] = nil; save(s) } }

    static func folders() -> [String: [String: String]] { lock.withLock { load().folders } }

    static func anchor() -> NSFileProviderSyncAnchor { lock.withLock { NSFileProviderSyncAnchor(Data(String(load().anchor).utf8)) } }

    static func bump() -> NSFileProviderSyncAnchor {
        lock.withLock {
            var s = load()
            s.anchor += 1
            save(s)
            return NSFileProviderSyncAnchor(Data(String(s.anchor).utf8))
        }
    }
}

/// Download and upload progress for Files, and its cancel button for the core.
final class Reporter: VaultSpecDriveCore.Transfer, @unchecked Sendable {
    private let shown: Progress

    init(_ progress: Progress) { shown = progress }

    func progress(done: Int64, total: Int64) -> Bool {
        if total > 0 { shown.totalUnitCount = total }
        shown.completedUnitCount = done
        return !shown.isCancelled
    }
}

/// Carries a non-Sendable value (a completion handler or a framework object) to the work queue, where it's used once.
struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

func mediaType(_ name: String, _ type: UTType?) -> String {
    type?.preferredMIMEType ?? UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
}

/// The core's problems, as Files understands them.
func fileProviderError(_ error: Error) -> Error {
    switch error {
    case is NSFileProviderError: return error
    case DriveError.SignedOut: return NSFileProviderError(.notAuthenticated)
    case DriveError.Offline: return NSFileProviderError(.serverUnreachable)
    case DriveError.Cancelled: return CocoaError(.userCancelled)
    case DriveError.Server(status: 404, _, _): return NSFileProviderError(.noSuchItem)
    case DriveError.Server(status: 409, _, _): return NSFileProviderError(.filenameCollision)
    case DriveError.Server(status: 413, _, _), DriveError.Server(status: 507, _, _): return NSFileProviderError(.insufficientQuota)
    case DriveError.Server(status: 401, _, _), DriveError.Server(status: 403, _, _): return NSFileProviderError(.notAuthenticated)
    default: return NSFileProviderError(.cannotSynchronize)
    }
}
