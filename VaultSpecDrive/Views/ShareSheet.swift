import SwiftUI
import VaultSpecDriveCore

/// Sharing one file or folder: a link anyone can open, and people with VaultSpec addresses.
struct ShareSheet: View {
    @Environment(DriveModel.self) private var drive
    @Environment(\.dismiss) private var dismiss
    let entry: Entry

    @State private var link: DriveLink?
    @State private var people: [Share] = []
    @State private var loaded = false
    @State private var address = ""
    @State private var canEdit = false
    @State private var password = ""
    @State private var usePassword = false
    @State private var working: String?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let link {
                        LabeledContent("Link") {
                            Text(link.url).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if let url = URL(string: link.url) {
                            ShareLink(item: url) { Label("Send link", systemImage: "square.and.arrow.up") }
                        }
                        Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.string = link.url }
                        Picker("Expires", selection: Binding(get: { Expiry(link.expiresAt) }, set: { e in Task { await setExpiry(e) } })) {
                            ForEach(Expiry.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        if link.password { Label("Needs a password", systemImage: "lock.fill").foregroundStyle(.secondary) }
                        LabeledContent("Opened", value: link.maxDownloads.map { "\(link.downloads) of \($0)" } ?? "\(link.downloads)")
                        Button("Remove link", systemImage: "link.badge.minus", role: .destructive) { Task { await removeLink() } }
                    } else {
                        Toggle("Protect with a password", isOn: $usePassword)
                        if usePassword {
                            SecureField("Link password", text: $password).textContentType(.newPassword)
                        }
                        Button { Task { await makeLink() } } label: {
                            Label(working == "link" ? "Encrypting the link…" : "Create link", systemImage: "link")
                        }
                        .disabled(working != nil || (usePassword && password.count < 4))
                    }
                } header: {
                    Text("Link")
                } footer: {
                    Text("Anyone with the link can open it in a browser. The key is in the part of the link after #, which never reaches VaultSpec's servers.")
                }

                Section {
                    ForEach(people, id: \.id) { share in
                        HStack {
                            Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(Theme.mail)
                            VStack(alignment: .leading) {
                                Text(share.address).lineLimit(1)
                                Text(working == share.id ? "Giving it new keys…" : share.role == "edit" ? "Can edit" : "Can view")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                Picker("Role", selection: Binding(get: { share.role }, set: { r in Task { await setRole(share, r) } })) {
                                    Text("Can view").tag("view")
                                    Text("Can edit").tag("edit")
                                }
                                Button("Remove", systemImage: "person.badge.minus", role: .destructive) { Task { await remove(share) } }
                            } label: {
                                Image(systemName: "ellipsis.circle").font(.title3)
                            }
                            .disabled(working != nil)
                        }
                    }
                    HStack {
                        TextField("name@vaultspec.me", text: $address)
                            .keyboardType(.emailAddress).textContentType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { Task { await add() } }
                        Button("Add") { Task { await add() } }
                            .disabled(!address.contains("@") || working != nil)
                    }
                    Toggle("Can edit", isOn: $canEdit)
                } header: {
                    Text("People")
                } footer: {
                    Text("They need a VaultSpec address. Removing someone gives everything inside new keys, so they can't open later changes.")
                }

                if let problem {
                    Section { Text(problem).foregroundStyle(Theme.danger) }
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .overlay { if !loaded { ProgressView() } }
            .task { await load() }
        }
    }

    private func load() async {
        let id = entry.id
        do {
            async let links = drive.session.run { try $0.links() }
            async let shares = drive.session.run { try $0.shares() }
            link = try await links.first { $0.nodeId == id }
            people = try await shares.filter { $0.nodeId == id }
        } catch {
            problem = describe(error)
        }
        loaded = true
    }

    private func attempt(_ tag: String, _ work: () async throws -> Void) async {
        working = tag
        problem = nil
        defer { working = nil }
        do { try await work() } catch { problem = describe(error) }
    }

    private func makeLink() async {
        let id = entry.id, pass = usePassword ? password : nil
        await attempt("link") {
            _ = try await drive.session.run { try $0.createLink(id: id, password: pass, expiresAt: nil, maxDownloads: nil) }
            password = ""
            await load()
        }
    }

    private func removeLink() async {
        guard let id = link?.id else { return }
        await attempt("link") {
            try await drive.session.run { try $0.removeLink(linkId: id) }
            link = nil
        }
    }

    private func setExpiry(_ e: Expiry) async {
        guard let link else { return }
        let id = link.id, max = link.maxDownloads, at = e.date
        await attempt("link") {
            try await drive.session.run { try $0.updateLink(linkId: id, expiresAt: at, maxDownloads: max) }
            await load()
        }
    }

    private func add() async {
        let id = entry.id, who = address.trimmingCharacters(in: .whitespaces).lowercased(), role = canEdit ? "edit" : "view"
        guard who.contains("@") else { return }
        await attempt("add") {
            let share = try await drive.session.run { try $0.shareWith(id: id, address: who, role: role) }
            people.append(share)
            address = ""
        }
    }

    private func setRole(_ share: Share, _ role: String) async {
        guard role != share.role else { return }
        let id = share.id
        await attempt(share.id) {
            try await drive.session.run { try $0.setRole(shareId: id, role: role) }
            people = people.map { $0.id == id ? Share(id: $0.id, nodeId: $0.nodeId, address: $0.address, role: role) : $0 }
        }
    }

    private func remove(_ share: Share) async {
        let id = share.id
        await attempt(share.id) {
            _ = try await drive.session.run { try $0.unshare(shareId: id) }
            people.removeAll { $0.id == id }
            drive.changed()
        }
    }
}

/// How long a link works.
enum Expiry: CaseIterable, Hashable {
    case never, day, week, month

    init(_ iso: String?) {
        guard let iso, let date = try? Date(iso, strategy: .iso8601) else { self = .never; return }
        let days = date.timeIntervalSinceNow / 86_400
        self = days <= 1.5 ? .day : days <= 8 ? .week : .month
    }

    var label: String {
        switch self {
        case .never: "Never"
        case .day: "In a day"
        case .week: "In a week"
        case .month: "In a month"
        }
    }

    var date: String? {
        let days: Double? = switch self {
        case .never: nil
        case .day: 1
        case .week: 7
        case .month: 30
        }
        return days.map { Date.now.addingTimeInterval($0 * 86_400).formatted(.iso8601) }
    }
}
