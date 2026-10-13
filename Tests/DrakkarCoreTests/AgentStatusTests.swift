import DrakkarCore
import Testing

@Test("Rollup picks error over needs you over working over done")
func rollupOrder() {
    #expect(AgentStatus.rollup([.done, .working, .needsYou]) == .needsYou)
    #expect(AgentStatus.rollup([.working, .error, .needsYou]) == .error)
    #expect(AgentStatus.rollup([.done, .idle]) == .done)
    #expect(AgentStatus.rollup([]) == .idle)
}

@Test("RGBA renders as #RRGGBB")
func rgbaHex() {
    #expect(RGBA(hex: 0xCC7832).hexString == "#CC7832")
}
