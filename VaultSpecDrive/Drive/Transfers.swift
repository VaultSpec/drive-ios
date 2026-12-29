import Foundation
import ImageIO
import Observation
import os
import UniformTypeIdentifiers
import VaultSpecDriveCore

/// One upload or download the person can see: its progress, and how it ended.
@Observable
final class Transfer: Identifiable {
    enum State: Equatable { case running, waiting, done, failed(String) }
    let id = UUID()
    let name: String
    let upload: Bool
    var done: Int64 = 0
    var total: Int64
    var state: State = .running
    /// For an upload, its record: it carries on from this.
    var pending: Transfers.Pending?
    /// Set when the person stops it; the core checks it between chunks.
    let cancel = OSAllocatedUnfairLock(initialState: false)

    init(name: String, upload: Bool, total: Int64) {
        self.name = name
        self.upload = upload
        self.total = total
    }

    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

/// Hands the core's progress to a `Transfer` on the main thread, and its stop button back.
nonisolated final class ProgressBridge: VaultSpecDriveCore.Transfer, @unchecked Sendable {
    private let report: @Sendable (Int64, Int64) -> Void
    private let stopped: @Sendable () -> Bool

    @MainActor init(_ t: Transfer) {
        let cancel = t.cancel
        stopped = { cancel.withLock { $0 } }
        report = { [weak t] done, total in Task { @MainActor in t?.done = done; if total > 0 { t?.total = total } } }
    }

    func progress(done: Int64, total: Int64) -> Bool {
        report(done, total)
        return !stopped()
    }
}

/// Uploads wait in a folder of the app's own, with a record of each (sealed by the core with the drive key), so one that
/// stops (no connection, the app closed) carries on from where it got to: only the chunks the server lacks are sent.
nonisolated enum Transfers {
    struct Pending: Codable, Sendable, Identifiable {
        var id: UUID
        /// From `startUpload`: opens only with this account's drive key.
        var record: String
        var name: String
        var file: String
        var parentId: String
        var thumbnail: Data?
    }

    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Uploads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var list: URL { folder.appending(path: "pending.json") }
    private static let lock = NSLock()

    static func pending() -> [Pending] {
        lock.withLock { (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? [] }
    }

    static func add(_ p: Pending) { change { $0.append(p) } }

    static func remove(_ id: UUID) {
        change { list in
            if let p = list.first(where: { $0.id == id }) { try? FileManager.default.removeItem(at: folder.appending(path: p.file).deletingLastPathComponent()) }
            list.removeAll { $0.id == id }
        }
    }

    static func eraseAll() {
        lock.withLock { try? FileManager.default.removeItem(at: folder) }
    }

    private static func change(_ edit: (inout [Pending]) -> Void) {
        lock.withLock {
            var all = (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? []
            edit(&all)
            try? JSONEncoder().encode(all).write(to: list, options: [.atomic, .completeFileProtection])
        }
    }

    /// Copies a picked file into the uploads folder (the picker's copy may go away), keeping its name.
    static func stage(_ source: URL, name: String? = nil) throws -> (id: UUID, relative: String, url: URL) {
        let id = UUID()
        let name = name ?? source.lastPathComponent
        let dir = folder.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appending(path: name)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: source, to: target)
        return (id, "\(id.uuidString)/\(name)", target)
    }

    static func mediaType(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// A small JPEG of an image, made here and sealed like the file (the web and Android do the same).
    static func thumbnail(_ url: URL) -> Data? {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
