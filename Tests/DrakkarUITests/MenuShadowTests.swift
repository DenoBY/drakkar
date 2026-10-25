import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Menus and dropdown lists cast shadow-menu")
struct MenuShadowTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        // A white page under the menu, so the shadow shows as darker pixels.
        let page = Surface(background: RGBA(hex: 0xFFFFFF))
        page.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = page
        return window
    }()

    @Test("The token is the design system's 0 8px 24px rgba(0,0,0,.4), a Core Animation radius of half the blur")
    func token() {
        let shadow = DesignTokens.Shadow.menu
        #expect(shadow.color == RGBA(hex: 0x000000, alpha: 0.4) && shadow.y == 8 && shadow.blur == 24)
        #expect(shadow.radius == 12)
    }

    @Test("A menu casts it from its rounded edge, and its layer no longer clips it off")
    func popupLayer() throws {
        let menu = PopupMenu([.item(MenuItem("Rename…")), .item(MenuItem("Delete"))], width: 240)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 300)))
        window.displayIfNeeded()
        let layer = try #require(menu.layer)
        #expect(layer.shadowOpacity == 0.4 && layer.shadowRadius == 12 && !layer.masksToBounds)
        #expect(layer.shadowPath?.boundingBox == menu.bounds)
    }

    @Test("The shadow falls below the menu, not above it")
    func fallsDown() throws {
        let menu = PopupMenu([.item(MenuItem("Rename…")), .item(MenuItem("Delete"))], width: 240)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 300)))
        window.displayIfNeeded()
        let frame = try #require(menu.superview).convert(menu.frame, to: nil)
        let image = try render(from: menu)
        let x = Int(frame.midX)
        // Window coordinates grow upwards, image rows downwards.
        let height = image.pixelsHigh
        let above = darkness(image, x: x, row: height - Int(frame.maxY) - 6)
        let below = darkness(image, x: x, row: height - Int(frame.minY) + 6)
        #expect(below > above + 0.1)
    }

    @Test("Dropdown lists of other windows cast it too")
    func otherLists() {
        #expect(
            FilterPopover(width: 240, label: "Branch") { _ in PopoverContent(rows: []) }.dropShadow
                == DesignTokens.Shadow.menu
        )
    }

    /// The window of `view` drawn the way Core Animation puts it on screen.
    private func render(from view: NSView) throws -> NSBitmapImageRep {
        var root = try #require(view.layer)
        while let up = root.superlayer { root = up }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: Int(root.bounds.width),
                height: Int(root.bounds.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        root.render(in: context)
        return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    }

    private func darkness(_ image: NSBitmapImageRep, x: Int, row: Int) -> CGFloat {
        1 - (image.colorAt(x: x, y: row)?.brightnessComponent ?? 1)
    }
}
