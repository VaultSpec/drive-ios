import Foundation

/// Where VaultSpec's servers are. The same as Drive for Android and the web.
nonisolated enum Servers {
    static let cloud = URL(string: "https://api.vaultspec.in")!
    static let drive = "https://drive.vaultspec.me/drive-api"
    static let mail = "https://mail.vaultspec.me/mail-api"
    /// Links people open in a browser start here.
    static let web = "https://drive.vaultspec.me"
}
