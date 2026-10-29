import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
struct SyntaxStyleTests {
    private let python = SyntaxLanguage.forPath("a.py")

    /// Colours `text` in `font` with one token over `token`, as the editor does.
    private func colored(_ text: String, font: NSFont, token: SyntaxToken) -> NSTextStorage {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        var coloring = SyntaxColoring()
        coloring.reset(storage, language: python, semantic: [token])
        return storage
    }

    private func traits(_ storage: NSTextStorage, at offset: Int) -> NSFontTraitMask {
        let font = storage.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
        return font.map { NSFontManager.shared.traits(of: $0) } ?? []
    }

    /// The base font of a text: the editor's, or that of a field set in another font and size.
    enum Base: CaseIterable, Sendable {
        case editor
        case field

        @MainActor var font: NSFont {
            switch self {
            case .editor: FilesFonts.code
            case .field: NSFont.monospacedSystemFont(ofSize: 17, weight: .regular)
            }
        }
    }

    @Test(
        "A styled token is drawn in the text's own font made italic, bold or underlined, at its size",
        arguments: Base.allCases
    )
    func styledToken(_ kind: Base) throws {
        BundledFonts.register()
        let base = kind.font
        let italic = SyntaxToken(range: 0..<4, role: .variable, style: .italic)
        let storage = colored("name = 1", font: base, token: italic)
        let font = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(traits(storage, at: 0).contains(.italicFontMask))
        #expect(font.pointSize == base.pointSize)
        #expect(font.familyName == base.familyName)
        #expect(
            storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                == DesignTokens.Color.syntaxVariable.nsColor
        )
        #expect(storage.attribute(.font, at: 5, effectiveRange: nil) as? NSFont == base)

        let tag = SyntaxToken(range: 0..<4, role: .docTag)
        let tagged = colored("name = 1", font: base, token: tag)
        #expect(traits(tagged, at: 0).contains([.boldFontMask, .italicFontMask]))
        if kind == .editor {
            let face = (tagged.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName
            #expect(face == "JetBrainsMono-BoldItalic")
        }
        #expect(
            tagged.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue
        )
        #expect(tagged.attribute(.underlineStyle, at: 5, effectiveRange: nil) == nil)
    }

    @Test("A token that loses its style gives the text back its upright font and no underline")
    func styleGoes() {
        BundledFonts.register()
        let base = FilesFonts.code
        let token = SyntaxToken(range: 0..<4, role: .docTag)
        let storage = NSTextStorage(string: "name = 1", attributes: [.font: base])
        var coloring = SyntaxColoring()
        coloring.reset(storage, language: python, semantic: [token])
        coloring.apply(to: storage, language: python, semantic: [], edited: nil)
        #expect(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == base)
        #expect(storage.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)
    }
}
