import AppKit
import DrakkarCore
import DrakkarUI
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
