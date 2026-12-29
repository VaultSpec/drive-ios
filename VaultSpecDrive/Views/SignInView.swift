import SwiftUI
import VaultSpecAccount

/// Signing in (or making an account) with a VaultSpec account, then the second step: approve on the phone, or a code.
struct SignInView: View {
    @Environment(AppModel.self) private var app

    private enum Step {
        case signIn
        case create
        case approve(TwoFactorPending, PhoneApproval)
        case code(TwoFactorPending)
        case recoveryKey(SignedIn, String)
    }

    @State private var step: Step = .signIn
    @State private var name = Keychain.account?.name ?? ""
    @State private var password = ""
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    switch step {
                    case .signIn: signIn
                    case .create: CreateAccount(working: $working, problem: $problem) { signedIn, key in step = .recoveryKey(signedIn, key) } back: { step = .signIn }
                    case .approve(let pending, let approval): ApprovePhone(pending: pending, approval: approval, done: finish) {
                        step = .code(pending)
                    } again: { await askPhone(pending) }
                    case .code(let pending): CodeEntry(pending: pending, done: finish) { step = .signIn }
                    case .recoveryKey(let signedIn, let key): RecoveryKey(key: key) { await finish(signedIn) }
                    }
                    if let problem {
                        Text(problem).font(.callout).foregroundStyle(Theme.danger).multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(working)
            .overlay { if working { ProgressView().controlSize(.large) } }
        }
    }

    private var signIn: some View {
        VStack(spacing: 24) {
            VStack(spacing: 12) {
                DriveLogo(size: 72)
                Text("VaultSpec Drive").font(.largeTitle.bold())
                Text("Your files, encrypted on this iPhone before they're stored.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.top, 32)
            VStack(spacing: 12) {
                TextField("Username or VaultSpec address", text: $name)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .fieldStyle()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit { Task { await signInTapped() } }
                    .fieldStyle()
            }
            Button { Task { await signInTapped() } } label: {
                Text("Sign in").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
            Button("Create a VaultSpec account") { problem = nil; step = .create }
        }
    }

    private func signInTapped() async {
        problem = nil
        working = true
        defer { working = false }
        do {
            switch try await app.accounts.signIn(name: name.trimmingCharacters(in: .whitespaces), password: password) {
            case .signedIn(let signedIn): await finish(signedIn)
            case .twoFactorRequired(let pending): await askPhone(pending)
            case .failed: problem = "That username and password don't match."
            }
        } catch {
            problem = describe(error)
        }
    }

    /// Asks the phone first; if no phone has VaultSpec Authenticator set up, the code instead.
    private func askPhone(_ pending: TwoFactorPending) async {
        problem = nil
        if let approval = try? await app.accounts.askPhone(pending) {
            step = .approve(pending, approval)
        } else {
            step = .code(pending)
        }
    }

    private func finish(_ signedIn: SignedIn) async {
        problem = nil
        working = true
        defer { working = false }
        password = ""
        do {
            try await app.signedIn(signedIn)
        } catch {
            problem = describe(error)
        }
    }
}

/// VaultSpec Authenticator on the person's phone shows three numbers: they tap the one shown here.
private struct ApprovePhone: View {
    @Environment(AppModel.self) private var app
    let pending: TwoFactorPending
    let approval: PhoneApproval
    let done: (SignedIn) async -> Void
    let useCode: () -> Void
    let again: () async -> Void
    @State private var deadline = Date.distantFuture
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 44)).foregroundStyle(Theme.accent).padding(.top, 40)
            Text("Approve on your phone").font(.title.bold())
            Text("Open VaultSpec Authenticator and tap this number.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text("\(approval.number)")
                .font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
                .frame(width: 140, height: 120)
                .glassEffect(.regular, in: .rect(cornerRadius: 28))
                .accessibilityLabel("Number \(approval.number)")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(deadline.timeIntervalSince(context.date)))
                if left > 0 {
                    Text("Waiting · \(left / 60):\(String(format: "%02d", left % 60))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    VStack(spacing: 12) {
                        Text("The request ran out.").font(.callout).foregroundStyle(.secondary)
                        Button("Send a new request") { Task { await again() } }.buttonStyle(.glass)
                    }
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(Theme.danger) }
            Button("Use a code instead", action: useCode)
        }
        .task(id: approval.requestId) {
            deadline = .now.addingTimeInterval(TimeInterval(approval.expiresIn))
            // Asks every two seconds until the phone says yes (or the time runs out)
            while !Task.isCancelled, Date.now < deadline {
                try? await Task.sleep(for: .seconds(2))
                do {
                    if try await app.accounts.phoneApproved(pending, approval) {
                        let signedIn = try await app.accounts.completeTwoFactor(pending, code: approval.pollToken)
                        await done(signedIn)
                        return
                    }
                } catch AccountClientError.offline {
                    continue
                } catch {
                    problem = describe(error)
                    return
                }
            }
        }
    }
}

/// The six-digit code from an authenticator app, or a recovery code.
private struct CodeEntry: View {
    @Environment(AppModel.self) private var app
    let pending: TwoFactorPending
    let done: (SignedIn) async -> Void
    let back: () -> Void
    @State private var code = ""
    @State private var working = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(Theme.accent).padding(.top, 40)
            Text("Two-step sign-in").font(.title.bold())
            Text("Enter the code from VaultSpec Authenticator, or a recovery code.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode).keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.title2.monospaced()).multilineTextAlignment(.center)
                .focused($focused)
                .fieldStyle()
                .onSubmit { Task { await submit() } }
            if let problem { Text(problem).font(.callout).foregroundStyle(Theme.danger) }
            Button { Task { await submit() } } label: { Text("Continue").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(code.trimmingCharacters(in: .whitespaces).count < 6 || working)
            Button("Back", action: back)
        }
        .onAppear { focused = true }
    }

    private func submit() async {
        working = true
        defer { working = false }
        problem = nil
        do {
            let signedIn = try await app.accounts.completeTwoFactor(pending, code: code.filter { !$0.isWhitespace })
            await done(signedIn)
        } catch AccountClientError.server(let status, _, _) where status == 400 || status == 401 {
            problem = "That code didn't work. Check it and try again."
        } catch {
            problem = describe(error)
        }
    }
}

/// A new VaultSpec account: a name at one of VaultSpec's domains, and a password.
private struct CreateAccount: View {
    @Environment(AppModel.self) private var app
    @Binding var working: Bool
    @Binding var problem: String?
    let created: (SignedIn, String) -> Void
    let back: () -> Void
    @State private var name = ""
    @State private var domain = accountDomains[0]
    @State private var password = ""
    @State private var again = ""
    @State private var status: NameStatus?

    var body: some View {
        VStack(spacing: 20) {
            Text("Create your account").font(.title.bold()).padding(.top, 32)
            Text("One VaultSpec account for Drive, Mail and Pass. Your password never leaves this iPhone.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Name", text: $name)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker("Domain", selection: $domain) {
                        ForEach(accountDomains, id: \.self) { Text("@\($0)").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .fieldStyle()
                switch status {
                case .available(let n): Label("\(n)@\(domain) is free", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                case .taken: Label("That name is taken", systemImage: "xmark.circle.fill").font(.footnote).foregroundStyle(Theme.danger)
                case .unavailable(let p): Label(nameProblem(p), systemImage: "exclamationmark.circle.fill").font(.footnote).foregroundStyle(Theme.danger)
                case nil: EmptyView()
                }
            }
            SecureField("Password (10 characters or more)", text: $password).textContentType(.newPassword).fieldStyle()
            SecureField("Password again", text: $again).textContentType(.newPassword).fieldStyle()
            if !again.isEmpty, again != password {
                Text("The passwords don't match.").font(.footnote).foregroundStyle(Theme.danger)
            }
            Button { Task { await create() } } label: { Text("Create account").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(!ready)
            Button("I have an account", action: back)
        }
        .task(id: name) {
            status = nil
            let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            guard !n.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            status = try? await app.accounts.checkName(n)
        }
    }

    private var ready: Bool {
        if case .available = status { return password.count >= 10 && password == again }
        return false
    }

    private func nameProblem(_ p: String) -> String {
        switch p {
        case "too_short": "Use at least 3 characters"
        case "too_long": "Use 40 characters or fewer"
        case "bad_character": "Use letters, numbers, dots, dashes or underscores"
        case "bad_start", "bad_end": "Start and end with a letter or number"
        case "double_separator": "Don't put two dots or dashes together"
        default: "That name can't be used"
        }
    }

    private func create() async {
        working = true
        defer { working = false }
        problem = nil
        do {
            let (signedIn, key) = try await app.accounts.signUp(name: name.trimmingCharacters(in: .whitespaces).lowercased(), domain: domain, password: password)
            created(signedIn, key)
        } catch {
            problem = describe(error)
        }
    }
}

/// Shown once after making an account: the only way back in if the password is forgotten.
private struct RecoveryKey: View {
    let key: String
    let next: () async -> Void
    @State private var saved = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "key.horizontal").font(.system(size: 44)).foregroundStyle(Theme.accent).padding(.top, 40)
            Text("Save your recovery key").font(.title.bold())
            Text("If you forget your password, this key is the only way back into your files. VaultSpec can't reset it for you.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text(key)
                .font(.body.monospaced()).multilineTextAlignment(.center).textSelection(.enabled)
                .padding(16).frame(maxWidth: .infinity)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: key]],
                                              options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)])
                copied = true
            }
            .buttonStyle(.glass)
            Toggle("I've saved it somewhere safe", isOn: $saved).padding(.top, 8)
            Button { Task { await next() } } label: { Text("Continue").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.large).disabled(!saved)
        }
    }
}

extension View {
    /// A text field on a soft rounded panel.
    func fieldStyle() -> some View {
        padding(.horizontal, 16).padding(.vertical, 14)
            .background(.fill.tertiary, in: .rect(cornerRadius: 14))
    }
}
