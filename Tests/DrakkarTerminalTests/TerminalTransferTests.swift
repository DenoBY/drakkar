import AppKit
import Testing

@testable import DrakkarTerminal

/// What a paste or drop on a terminal of another machine carries there: files or an image alone, never text.
@MainActor
struct TerminalTransferTests {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private static func transfer(_ fill: (NSPasteboard) -> Void) -> TerminalTransfer? {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        fill(pasteboard)
        return pasteboard.terminalTransfer
    }

    private static func image() -> NSImage {
        NSImage(size: NSSize(width: 2, height: 2), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
    }

    @Test("The pasteboard's own PNG goes as it is")
    func ownPNG() throws {
        let tiff = try #require(Self.image().tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        #expect(Self.transfer { $0.setData(png, forType: .png) } == .image(png))
    }

    @Test("An image of another type goes as PNG")
    func convertedImage() throws {
        let tiff = try #require(Self.image().tiffRepresentation)
        guard case .image(let png) = Self.transfer({ $0.setData(tiff, forType: .tiff) }) else {
            Issue.record("no image")
            return
        }
        #expect(Array(png.prefix(8)) == Self.pngSignature)
        #expect(NSImage(data: png)?.size == NSSize(width: 2, height: 2))
    }

    @Test("Files go in their order, before any image or name beside them")
    func files() {
        let urls = [URL(fileURLWithPath: "/tmp/a b.png"), URL(fileURLWithPath: "/tmp/notes.txt")]
        #expect(Self.transfer { $0.writeObjects(urls.map { $0 as NSURL }) } == .files(urls))
    }

    @Test("Text, or an image with text, pastes as usual")
    func text() throws {
        let tiff = try #require(Self.image().tiffRepresentation)
        #expect(Self.transfer { _ in } == nil)
        #expect(Self.transfer { $0.setString("text", forType: .string) } == nil)
        let captioned = Self.transfer { pasteboard in
            pasteboard.declareTypes([.tiff, .string], owner: nil)
            pasteboard.setData(tiff, forType: .tiff)
            pasteboard.setString("caption", forType: .string)
        }
        #expect(captioned == nil)
    }

    @Test("Paths on the other machine paste escaped and joined by spaces, as a drop of files here does")
    func pastedPaths() {
        #expect(TerminalView.pastedText(of: ["/home/dev/s/1/paste.png"]) == "/home/dev/s/1/paste.png")
        #expect(
            TerminalView.pastedText(of: ["/home/dev/a b.png", "/tmp/x(1).txt"])
                == #"/home/dev/a\ b.png /tmp/x\(1\).txt"#
        )
    }
}
