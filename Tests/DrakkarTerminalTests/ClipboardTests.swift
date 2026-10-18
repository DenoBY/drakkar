import AppKit
import Testing

@testable import DrakkarTerminal

@MainActor
private func withPasteboard(_ fill: (NSPasteboard) -> Void) -> Bool {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    fill(pasteboard)
    return pasteboard.holdsOnlyImage
}

@MainActor
private func imageData() -> Data {
    let image = NSImage(size: NSSize(width: 2, height: 2), flipped: false) { rect in
        NSColor.red.setFill()
        rect.fill()
        return true
    }
    return image.tiffRepresentation ?? Data()
}

@Test("A pasteboard with only an image is pasted as ⌃V")
@MainActor
func onlyImage() {
    #expect(withPasteboard { $0.setData(imageData(), forType: .tiff) })
    #expect(withPasteboard { $0.writeObjects([NSImage(data: imageData()) ?? NSImage()]) })
}

@Test("Text, files or nothing on the pasteboard keep the ordinary paste")
@MainActor
func notOnlyImage() {
    #expect(!withPasteboard { _ in })
    #expect(!withPasteboard { $0.setString("text", forType: .string) })
    #expect(!withPasteboard { $0.writeObjects([URL(fileURLWithPath: "/tmp/a.png") as NSURL]) })
    #expect(
        !withPasteboard { pasteboard in
            pasteboard.declareTypes([.tiff, .string], owner: nil)
            pasteboard.setData(imageData(), forType: .tiff)
            pasteboard.setString("caption", forType: .string)
        }
    )
}
