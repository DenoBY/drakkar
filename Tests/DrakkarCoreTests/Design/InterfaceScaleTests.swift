import DrakkarCore
import Testing

@Suite("Interface scale")
struct InterfaceScaleTests {
    private let largest = InterfaceScale.factor(forFontSize: 15)

    @Test("A font size scales exactly")
    func fontSizeExact() {
        #expect(InterfaceScale.factor(forFontSize: 13) == 1)
        #expect(abs(InterfaceScale.scaled(12, by: largest) - 12 * 15 / 13) < 0.0001)
    }

    @Test("A length scales to a whole point")
    func lengthRounds() {
        #expect(InterfaceScale.length(DesignTokens.Space.Base.s8, by: largest) == 9)
        #expect(InterfaceScale.length(24, by: InterfaceScale.factor(forFontSize: 14)) == 26)
        #expect(InterfaceScale.length(24, by: largest) == 28)
    }

    @Test("A style keeps its family and weight; its line height rounds")
    func styleScales() {
        let body = DesignTokens.Text.Base.body.scaled(by: largest)
        #expect(body.family == DesignTokens.Text.Base.body.family)
        #expect(body.weight == DesignTokens.Text.Base.body.weight)
        #expect(abs(body.size - 15) < 0.0001)
        #expect(body.lineHeight == 21)
    }

    @Test("Code and the terminal keep their base styles")
    func codeAndTerminalUnscaled() {
        #expect(DesignTokens.Text.code == DesignTokens.Text.Base.code)
        #expect(DesignTokens.Text.terminal == DesignTokens.Text.Base.terminal)
    }
}
