import Foundation

/// Files kept on this iPhone to open without a connection. Each stays encrypted as it came from the server; the core's
/// record (sealed with the drive key) opens it. Nothing decrypted is kept.
nonisolated enum Offline {
    struct Copy: Codable, Sendable {
        var name: String
        var revisionId: String
        var record: String
    }

    private static let lock = NSLock()

    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Offline", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var index: URL { folder.appending(path: "index.json") }

    static func dataPath(_ id: String) -> String { folder.appending(path: "\(id).data").path }

    static func all() -> [String: Copy] {
        lock.withLock { read() }
    }

    static func copy(_ id: String) -> Copy? { all()[id] }

    static func keep(_ id: String, _ copy: Copy) { change { $0[id] = copy } }

    static func remove(_ id: String) {
        change { $0[id] = nil }
        try? FileManager.default.removeItem(atPath: dataPath(id))
    }

    static func eraseAll() {
        lock.withLock { try? FileManager.default.removeItem(at: folder) }
    }

    private static func read() -> [String: Copy] {
        (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([String: Copy].self, from: $0) } ?? [:]
    }

    private static func change(_ edit: (inout [String: Copy]) -> Void) {
        lock.withLock {
            var all = read()
            edit(&all)
            try? JSONEncoder().encode(all).write(to: index, options: [.atomic, .completeFileProtection])
        }
    }
}
