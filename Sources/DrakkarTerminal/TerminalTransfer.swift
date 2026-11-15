import AppKit

/// An image or files pasted or dropped on a terminal whose program can read neither this Mac's clipboard nor its
/// paths, as one on another machine: the owner of the terminal carries them there and pastes their paths.
package enum TerminalTransfer: Sendable, Hashable {
    /// The clipboard's image, as PNG.
    case image(Data)
    /// Files, in their order on the pasteboard.
    case files([URL])
}

extension NSPasteboard {
    /// What a paste or drop of the pasteboard carries to another machine: its files, else an image alone; `nil` for
    /// text, which pastes as usual.
    var terminalTransfer: TerminalTransfer? {
        let files = fileURLs
        if !files.isEmpty { return .files(files) }
        guard holdsOnlyImage, let png = pngData else { return nil }
        return .image(png)
    }

    /// The image as PNG: the pasteboard's own PNG when it has one, else its image converted.
    private var pngData: Data? {
        if let png = data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: self), let tiff = image.tiffRepresentation,
            let bitmap = NSBitmapImageRep(data: tiff)
        else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

extension TerminalView {
    /// Pastes paths of files on the terminal's machine, escaped for a shell and joined by spaces as a drop of files
    /// pastes them.
    package func pastePaths(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        sendText(Self.pastedText(of: paths))
    }

    /// The text ``pastePaths(_:)`` pastes.
    static func pastedText(of paths: [String]) -> String {
        paths.map(\.shellEscaped).joined(separator: " ")
    }
}
