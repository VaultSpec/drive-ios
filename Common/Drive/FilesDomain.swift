import FileProvider

/// VaultSpec Drive as a place in the Files app (the DriveFiles extension).
nonisolated enum FilesDomain {
    static var domain: NSFileProviderDomain { NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("drive"), displayName: "VaultSpec Drive") }

    /// Shows Drive in Files: the extension gets its own copy of the keys, kept on this iPhone.
    static func add(keys: Data) async throws {
        Keychain.filesKeys = keys
        do {
            try await NSFileProviderManager.add(domain)
        } catch {
            Keychain.filesKeys = nil
            throw error
        }
    }

    static func remove() async {
        Keychain.filesKeys = nil
        try? await NSFileProviderManager.remove(domain)
    }

    /// Something changed: Files looks again.
    static func signal() {
        guard Keychain.filesOn else { return }
        NSFileProviderManager(for: domain)?.signalEnumerator(for: .workingSet) { _ in }
    }
}
