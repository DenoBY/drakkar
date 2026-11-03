import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Scratch dot on the mode rail")
struct ModeRailScratchDotTests {
    @Test("An agent at rest with nothing unseen wears no dot")
    func atRest() {
        #expect(ModeRail.scratchDot(.idle, unseen: nil) == .hidden)
        #expect(ModeRail.scratchDot(.stopped, unseen: nil) == .hidden)
        #expect(ModeRail.scratchDot(.done, unseen: nil) == .hidden)
    }

    @Test("Work, a question and a failure show their status")
    func busy() {
        #expect(ModeRail.scratchDot(.working, unseen: nil) == .working)
        #expect(ModeRail.scratchDot(.waiting(agents: 1), unseen: nil) == .workingRing)
        #expect(ModeRail.scratchDot(.needsYou, unseen: nil) == .waiting)
        #expect(ModeRail.scratchDot(.error, unseen: nil) == .error)
        #expect(ModeRail.scratchDot(.exited(code: 1), unseen: nil) == .error)
    }

    @Test("An unseen event keeps the dot of the current status for its ring")
    func unseen() {
        #expect(ModeRail.scratchDot(.done, unseen: .done) == .done)
        #expect(ModeRail.scratchDot(.idle, unseen: .done) == .idle)
    }
}
