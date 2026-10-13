import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@MainActor
@Test("The bundled Geist and JetBrains Mono replace the system font once registered")
func bundledFontsRegister() {
    BundledFonts.register()
    #expect(DesignTokens.Text.body.nsFont.familyName == DesignTokens.Font.sans)
    #expect(DesignTokens.Text.bodyStrong.nsFont.fontName == "Geist-Medium")
    #expect(DesignTokens.Text.title.nsFont.fontName == "Geist-SemiBold")
    #expect(DesignTokens.Text.code.nsFont.familyName == DesignTokens.Font.mono)
}
