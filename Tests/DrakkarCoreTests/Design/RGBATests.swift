import DrakkarCore
import Testing

@Test("RGBA renders as #RRGGBB")
func rgbaHex() {
    #expect(RGBA(hex: 0xCC7832).hexString == "#CC7832")
}
