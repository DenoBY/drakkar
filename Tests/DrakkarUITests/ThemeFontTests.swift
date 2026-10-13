import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@MainActor
@Test("Mono styles resolve to a fixed-pitch font even without JetBrains Mono installed")
func monoFontIsFixedPitch() {
    #expect(DesignTokens.Text.code.nsFont.isFixedPitch)
}

@MainActor
@Test("An installed family is used instead of the system font")
func installedFamilyIsUsed() {
    let style = TextStyle(family: "Menlo", size: 12, lineHeight: 18, weight: 400, tracking: 0)
    #expect(style.nsFont.familyName == "Menlo")
}
