import IOKit.pwr_mgt
import Testing

@testable import DrakkarHostDarwin

/// A scheduled run waits out a dark wake: the Mac sleeps again within a minute, its network with it.
@Suite("Mac wake state")
struct MacWakeStateTests {
    @Test("A wake without graphics is dark, one with graphics is full")
    func capabilities() {
        let cpu = UInt32(kIOPMSystemCapabilityCPU)
        let network = UInt32(kIOPMSystemCapabilityNetwork)
        let full = cpu | UInt32(kIOPMSystemCapabilityGraphics) | UInt32(kIOPMSystemCapabilityAudio) | network
        #expect(!MacWakeState.isFull(cpu | network))
        #expect(!MacWakeState.isFull(cpu))
        #expect(MacWakeState.isFull(full))
    }

    @Test("The power manager tells this Mac's capabilities, the CPU's among them")
    func readsRootDomain() throws {
        let capabilities = try #require(MacWakeState.capabilities())
        #expect(capabilities & UInt32(kIOPMSystemCapabilityCPU) != 0)
    }
}
