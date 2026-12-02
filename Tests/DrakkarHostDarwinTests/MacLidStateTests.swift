import DrakkarProtocol
import Testing

@testable import DrakkarHostDarwin

@Suite("Mac lid state")
struct MacLidStateTests {
    @Test("No clamshell is no lid; the lid sleeps the Mac unless a display and power keep it awake")
    func lid() {
        #expect(MacLidState.lid(clamshell: nil, causesSleep: nil) == .noLid)
        #expect(MacLidState.lid(clamshell: false, causesSleep: true) == .sleeps)
        #expect(MacLidState.lid(clamshell: true, causesSleep: false) == .staysAwake)
        #expect(MacLidState.lid(clamshell: false, causesSleep: nil) == nil)
    }
}
