import AppKit
import DrakkarCore
import DrakkarUI
import SwiftUI
import Testing

@MainActor
@Suite("Text styles that took the place of fonts mixed by hand")
struct MixedFontStyleTests {
    private typealias Base = DesignTokens.Text.Base

    private func resized(_ style: TextStyle, to size: Double) -> NSFont? {
        NSFont(descriptor: style.nsFont.fontDescriptor, size: size)
    }

    @Test(
        "Each is the font the code mixed before, at Interface font size 13, 14 and 15",
        arguments: [13.0, 14, 15]
    )
    func sameFonts(fontSize: Double) {
        let factor = InterfaceScale.factor(forFontSize: fontSize)
        func at(_ style: TextStyle) -> TextStyle { style.scaled(by: factor) }
        let heading = at(Base.heading).size
        let small = at(Base.small).size
        let medium = NSFont.systemFont(ofSize: at(Base.row).size, weight: .medium)

        #expect(at(Base.bodyLarge).nsFont == resized(at(Base.body), to: heading), "agent glyphs, Open file's query")
        #expect(at(Base.monoLarge).nsFont == resized(Base.code, to: heading), "the folder of Share parts")
        #expect(at(Base.rowStrong).nsFont == medium, "a connection's name in its row")
        #expect(at(Base.monoLabel).nsFont == at(Base.monoSmall).nsFont.withSize(small), "code in an Inbox card")
        #expect(at(Base.smallSemibold).nsFont == at(Base.bodySemibold).nsFont.withSize(small), "Save of a note")
        #expect(
            at(Base.monoTiny).nsFont == at(Base.monoSmall).nsFont.withSize(at(Base.monoTiny).size),
            "the ignored chip"
        )
        #expect(at(Base.monoBody).nsFont == resized(at(Base.monoRow), to: at(Base.body).size), "a title's name")
    }

    @Test(
        "Each bold style is the font NSFontManager made bold before, at Interface font size 13, 14 and 15",
        arguments: [13.0, 14, 15]
    )
    func sameBoldFonts(fontSize: Double) throws {
        let factor = InterfaceScale.factor(forFontSize: fontSize)
        func at(_ style: TextStyle) -> TextStyle { style.scaled(by: factor) }
        func bold(_ style: TextStyle) -> NSFont {
            NSFontManager.shared.convert(at(style).nsFont, toHaveTrait: .boldFontMask)
        }

        // The system font made bold is another object of the same face.
        let words = try #require(drawn("What to do: ", in: at(Base.bodyBold).nsFont))
        #expect(words == drawn("What to do: ", in: bold(Base.body)), "What to do of a failed run")
        #expect(words != drawn("What to do: ", in: at(Base.bodySemibold).nsFont))
        #expect(at(Base.monoBodyBold).nsFont == bold(Base.monoBody), "the file of Rename, a project of Run setup")
        #expect(at(Base.monoRowBold).nsFont == bold(Base.monoRow), "the folder of Delete files")
    }

    private func drawn(_ string: String, in font: NSFont) -> Data? {
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor.white])
        let size = NSSize(width: ceil(text.size().width) + 8, height: ceil(text.size().height) + 8)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            NSRect(origin: .zero, size: size).fill()
            text.draw(at: NSPoint(x: 4, y: 4))
            return true
        }
        return image.tiffRepresentation
    }

    private struct WeightedStyle {
        var style: TextStyle
        var base: TextStyle
        var weight: Font.Weight
    }

    private func picture(_ text: Text) -> Data? {
        let renderer = ImageRenderer(content: text.fixedSize().padding(4).background(Color.black))
        renderer.scale = 2
        return renderer.nsImage?.tiffRepresentation
    }

    @Test(
        "Each weighted style draws in SwiftUI as the weight put over its base style before",
        arguments: [13.0, 14, 15]
    )
    func sameWeightsInSwiftUI(fontSize: Double) throws {
        let factor = InterfaceScale.factor(forFontSize: fontSize)
        let pairs = [
            WeightedStyle(style: Base.rowBold, base: Base.row, weight: .bold),
            WeightedStyle(style: Base.rowStrong, base: Base.row, weight: .medium),
            WeightedStyle(style: Base.bodyStrong, base: Base.body, weight: .medium),
            WeightedStyle(style: Base.button, base: Base.row, weight: .semibold),
            WeightedStyle(style: Base.bodySemibold, base: Base.body, weight: .semibold),
            WeightedStyle(style: Base.titleRegular, base: Base.title, weight: .regular),
        ]
        for pair in pairs {
            let base = Font(pair.base.scaled(by: factor).nsFont)
            let drawn = try #require(picture(Text("Hamburg!").font(Font(pair.style.scaled(by: factor).nsFont))))
            #expect(
                drawn == picture(Text("Hamburg!").font(base.weight(pair.weight))),
                "weight \(pair.style.weight) at \(fontSize)"
            )
            #expect(
                drawn != picture(Text("Hamburg!").font(base)),
                "weight \(pair.style.weight) differs from its base at \(fontSize)"
            )
        }
    }

    @Test("The folder of Share parts keeps its family, size and weight")
    func sharePartsFolder() {
        let font = DesignTokens.Text.monoLarge.nsFont
        let code = DesignTokens.Text.code.nsFont
        #expect(font.familyName == code.familyName)
        #expect(font.pointSize == CGFloat(DesignTokens.Text.heading.size))
        #expect(NSFontManager.shared.weight(of: font) == NSFontManager.shared.weight(of: code))
        #expect(font.isFixedPitch)
    }
}
