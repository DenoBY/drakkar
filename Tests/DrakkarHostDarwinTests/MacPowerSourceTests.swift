import DrakkarTestSupport
import Testing

@testable import DrakkarHostDarwin

@Suite("Mac power source", .hangGuard)
struct MacPowerSourceTests {
    @Test("Only a battery of the Mac's own counts: a UPS and a mouse's do not")
    func power() {
        #expect(MacPowerSource.power(sources: ["InternalBattery"], providing: "Battery Power") == .battery)
        #expect(MacPowerSource.power(sources: ["InternalBattery"], providing: "AC Power") == .mains)
        #expect(MacPowerSource.power(sources: ["InternalBattery", "UPS"], providing: "UPS Power") == .mains)
        #expect(MacPowerSource.power(sources: ["InternalBattery"], providing: nil) == .mains)
        #expect(MacPowerSource.power(sources: ["UPS"], providing: "UPS Power") == .noBattery)
        #expect(MacPowerSource.power(sources: ["UPS"], providing: "Battery Power") == .noBattery)
        #expect(MacPowerSource.power(sources: [nil], providing: "AC Power") == .noBattery)
        #expect(MacPowerSource.power(sources: [], providing: "AC Power") == .noBattery)
    }

    @Test("It reads this Mac's power, and its changes end when it goes")
    func goes() async throws {
        var source: MacPowerSource? = MacPowerSource()
        #expect(source?.current != nil)
        let changes = source?.changes()
        source = nil
        for await _ in try #require(changes) {}
    }
}
