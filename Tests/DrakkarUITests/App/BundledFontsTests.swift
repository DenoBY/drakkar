import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@MainActor
@Test("The interface is set in the system font at the token's weight, code in the bundled JetBrains Mono")
func bundledFontsRegister() {
    BundledFonts.register()
    let system = { (style: TextStyle, weight: NSFont.Weight) in
        NSFont.systemFont(ofSize: style.size, weight: weight).fontName
    }
    #expect(DesignTokens.Text.body.nsFont.familyName == NSFont.systemFont(ofSize: 13).familyName)
    #expect(DesignTokens.Text.body.nsFont.fontName == system(DesignTokens.Text.body, .regular))
    #expect(DesignTokens.Text.bodyStrong.nsFont.fontName == system(DesignTokens.Text.bodyStrong, .medium))
    #expect(DesignTokens.Text.title.nsFont.fontName == system(DesignTokens.Text.title, .semibold))
    #expect(DesignTokens.Text.code.nsFont.familyName == DesignTokens.Font.mono)
}
