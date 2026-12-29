import SwiftUI
import VaultSpecAccount
import VaultSpecDriveCore

/// Drive's colours, the same as Drive for Android and the web: teal on near-black (or white).
enum Theme {
    static let accent = Color("AccentColor")
    static let teal = Color(red: 0x0E / 255, green: 0x8F / 255, blue: 0x86 / 255)
    static let logo = LinearGradient(colors: [Color(red: 0x1F / 255, green: 0xCF / 255, blue: 0xB0 / 255),
                                              Color(red: 0x0B / 255, green: 0x7F / 255, blue: 0x8C / 255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    static let mail = Color(red: 0x8B / 255, green: 0x7B / 255, blue: 0xFF / 255)
    static let danger = Color(red: 0xD9 / 255, green: 0x30 / 255, blue: 0x36 / 255)
}

/// The VaultSpec Drive icon: the twelve-bar mark with a folder cut out, white on the teal tile (web/public/logo.svg).
struct DriveLogo: View {
    var size: CGFloat = 64

    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width / 108
            context.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: 108 * s, height: 108 * s), cornerRadius: 24.3 * s),
                         with: .linearGradient(Gradient(colors: [Color(red: 0x1F / 255, green: 0xCF / 255, blue: 0xB0 / 255),
                                                                 Color(red: 0x0B / 255, green: 0x7F / 255, blue: 0x8C / 255)]),
                                               startPoint: .zero, endPoint: CGPoint(x: canvas.width, y: canvas.height)))
            context.drawLayer { layer in
                let bars: [(CGFloat, CGFloat)] = [(21, 34), (27, 42), (33, 52), (39, 62), (45, 72), (51, 78), (57, 78), (63, 72), (69, 62), (75, 52), (81, 42), (87, 34)]
                for (cx, h) in bars {
                    layer.fill(Path(roundedRect: CGRect(x: (cx - 2) * s, y: (54 - h / 2) * s, width: 4 * s, height: h * s), cornerRadius: 2 * s), with: .color(.white))
                }
                var folder = Path()
                folder.move(to: CGPoint(x: 31 * s, y: 41 * s))
                folder.addQuadCurve(to: CGPoint(x: 35 * s, y: 37 * s), control: CGPoint(x: 31 * s, y: 37 * s))
                folder.addLine(to: CGPoint(x: 46 * s, y: 37 * s))
                folder.addLine(to: CGPoint(x: 51 * s, y: 42 * s))
                folder.addLine(to: CGPoint(x: 73 * s, y: 42 * s))
                folder.addQuadCurve(to: CGPoint(x: 77 * s, y: 46 * s), control: CGPoint(x: 77 * s, y: 42 * s))
                folder.addLine(to: CGPoint(x: 77 * s, y: 68 * s))
                folder.addQuadCurve(to: CGPoint(x: 73 * s, y: 72 * s), control: CGPoint(x: 77 * s, y: 72 * s))
                folder.addLine(to: CGPoint(x: 35 * s, y: 72 * s))
                folder.addQuadCurve(to: CGPoint(x: 31 * s, y: 68 * s), control: CGPoint(x: 31 * s, y: 72 * s))
                folder.closeSubpath()
                layer.blendMode = .clear
                layer.stroke(folder, with: .color(.black), style: StrokeStyle(lineWidth: 4.5 * s, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("VaultSpec Drive")
    }
}

/// Words for the person: what went wrong, without codes.
func describe(_ error: Error) -> String {
    switch error {
    case let e as DriveProblem: return e.text
    case is SignedOut, DriveError.SignedOut: return "You were signed out. Sign in again."
    case DriveError.Server(_, _, let text): return text
    case DriveError.Offline: return "Can't reach VaultSpec. Check your connection."
    case DriveError.Cancelled: return "Stopped."
    case DriveError.Failed(let reason): return reason
    case AccountClientError.server(_, _, let message): return message
    case AccountClientError.offline: return "Can't reach VaultSpec. Check your connection."
    case let e as KeychainError:
        switch e {
        case .cancelled: return "\(Device.unlock.prefix(1).uppercased() + Device.unlock.dropFirst()) was cancelled."
        case .gone: return "\(Device.unlock) changed on this \(Device.name). Sign in with your VaultSpec password."
        case .failed: return "\(Device.unlock) couldn't open your keys. Sign in with your VaultSpec password."
        }
    default: return "Something went wrong. Try again."
    }
}

/// A problem to show as it is.
struct DriveProblem: Error { let text: String }

extension Int64 {
    /// 1.2 MB, 340 KB.
    var bytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
