import UniformTypeIdentifiers
import VaultSpecDriveCore

/// What kind of thing a file is, from its type: for its symbol.
struct Kind {
    let symbol: String

    init(_ entry: Entry) {
        if entry.folder { symbol = "folder.fill"; return }
        let type = entry.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (entry.name as NSString).pathExtension)
        guard let type else { symbol = "doc"; return }
        symbol = switch true {
        case type.conforms(to: .image): "photo"
        case type.conforms(to: .movie) || type.conforms(to: .video): "film"
        case type.conforms(to: .audio): "waveform"
        case type.conforms(to: .pdf): "doc.richtext"
        case type.conforms(to: .archive): "doc.zipper"
        case type.conforms(to: .spreadsheet): "tablecells"
        case type.conforms(to: .presentation): "rectangle.on.rectangle"
        case type.conforms(to: .sourceCode): "chevron.left.forwardslash.chevron.right"
        case type.conforms(to: .text): "doc.text"
        default: "doc"
        }
    }
}
