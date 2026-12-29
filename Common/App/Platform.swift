import LocalAuthentication
import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// What differs between the iPhone and the Mac apps, in one place: the words for this device and its unlock, and the
/// few platform calls the shared screens make.
enum Device {
    #if os(macOS)
    static let name = "Mac"
    /// For Cloud's list of signed-in devices.
    static let platform = "mac"
    /// The Mac opens the keys with Touch ID, or the Mac's own password where there's no Touch ID.
    static let policy = LAPolicy.deviceOwnerAuthentication
    #else
    static let name = "iPhone"
    static let platform = "ios"
    static let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
    #endif

    /// "Face ID", "Touch ID", or (a Mac without Touch ID) "your Mac password".
    static var unlock: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default:
            #if os(macOS)
            return "your Mac password"
            #else
            return "Face ID"
            #endif
        }
    }

    static var unlockSymbol: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.open"
        }
    }

    /// Copies text. A secret (a recovery key) stays on this device and, on the iPhone, clears after two minutes.
    static func copy(_ text: String, secret: Bool = false) {
        #if os(macOS)
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        // Clipboard managers leave it out of their history
        if secret { board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
        #else
        if secret {
            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]],
                                          options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)])
        } else {
            UIPasteboard.general.string = text
        }
        #endif
    }
}

extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

extension View {
    /// A name or address: no capitals, no corrections, the email keyboard.
    func plainInput(email: Bool = true) -> some View {
        #if os(macOS)
        autocorrectionDisabled()
        #else
        textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(email ? .emailAddress : .asciiCapable)
        #endif
    }

    /// A sheet's size on the Mac (the iPhone sizes sheets itself), with forms grouped as in System Settings.
    func macSheet(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        formStyle(.grouped).frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        #else
        self
        #endif
    }

    /// A small title in a sheet's bar on the iPhone; nothing on the Mac.
    func inlineTitle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
