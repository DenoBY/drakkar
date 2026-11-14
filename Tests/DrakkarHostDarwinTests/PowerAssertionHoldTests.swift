import IOKit.pwr_mgt
import Synchronization
import Testing

@testable import DrakkarHostDarwin

/// The power assertion that keeps this Mac awake, over IOKit calls that only record: a hold the Mac cannot get rid of
/// keeps it awake until Drakkar quits, one it lost lets it sleep under a working agent.
@Suite("Power assertion hold")
struct PowerAssertionHoldTests {
    /// What the hold asked of IOKit, in order.
    enum Call: Equatable {
        case create(String)
        case rename(IOPMAssertionID, String)
        case release(IOPMAssertionID)
    }

    /// IOKit calls that record and hand out ids 1, 2… or refuse with `refusal`.
    final class FakeAssertions: Sendable {
        let calls = Mutex<[Call]>([])
        let refusal = Mutex<IOReturn?>(nil)
        private let next = Mutex<IOPMAssertionID>(1)

        var assertions: PowerAssertions {
            PowerAssertions(
                create: { reason, id in
                    self.calls.withLock { $0.append(.create(reason)) }
                    if let refusal = self.refusal.withLock({ $0 }) { return refusal }
                    id = self.next.withLock { next in
                        defer { next += 1 }
                        return next
                    }
                    return kIOReturnSuccess
                },
                rename: { id, reason in self.calls.withLock { $0.append(.rename(id, reason)) } },
                release: { id in self.calls.withLock { $0.append(.release(id)) } }
            )
        }

        var recorded: [Call] { calls.withLock { $0 } }
    }

    @Test("Holding again while held renames the one assertion; release lets it go once, a second release is nothing")
    func oneAssertion() {
        let fake = FakeAssertions()
        let hold = PowerAssertionHold(assertions: fake.assertions, log: { _ in })
        #expect(hold.hold(reason: "Drakkar: 1 agent working"))
        #expect(hold.hold(reason: "Drakkar: 2 agents working"))
        #expect(hold.isHeld)
        hold.release()
        hold.release()
        #expect(!hold.isHeld)
        #expect(
            fake.recorded == [
                .create("Drakkar: 1 agent working"), .rename(1, "Drakkar: 2 agents working"), .release(1),
            ]
        )
    }

    @Test("A hold after a release takes a new assertion and releases that one, not the old")
    func holdAgain() {
        let fake = FakeAssertions()
        let hold = PowerAssertionHold(assertions: fake.assertions, log: { _ in })
        #expect(hold.hold(reason: "first"))
        hold.release()
        #expect(hold.hold(reason: "second"))
        hold.release()
        #expect(fake.recorded == [.create("first"), .release(1), .create("second"), .release(2)])
    }

    @Test("A refused assertion is told and not held: nothing is released for it, and the next hold asks again")
    func refused() {
        let fake = FakeAssertions()
        let told = Mutex<[String]>([])
        let hold = PowerAssertionHold(assertions: fake.assertions, log: { line in told.withLock { $0.append(line) } })
        fake.refusal.withLock { $0 = kIOReturnNotPermitted }
        #expect(!hold.hold(reason: "refused"))
        #expect(!hold.isHeld)
        hold.release()
        #expect(told.withLock { $0.count } == 1)
        fake.refusal.withLock { $0 = nil }
        #expect(hold.hold(reason: "granted"))
        #expect(fake.recorded == [.create("refused"), .create("granted")])
        hold.release()
    }

    @Test("A hold that goes away while held releases its assertion")
    func releasedOnDeinit() {
        let fake = FakeAssertions()
        do {
            let hold = PowerAssertionHold(assertions: fake.assertions, log: { _ in })
            #expect(hold.hold(reason: "held"))
        }
        #expect(fake.recorded == [.create("held"), .release(1)])
    }

    @Test("Holds asked at once from many threads take one assertion")
    func concurrentHolds() async {
        let fake = FakeAssertions()
        let hold = PowerAssertionHold(assertions: fake.assertions, log: { _ in })
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<32 {
                group.addTask { _ = hold.hold(reason: "agent \(index)") }
            }
        }
        hold.release()
        let recorded = fake.recorded
        #expect(recorded.filter { if case .create = $0 { true } else { false } }.count == 1)
        #expect(recorded.last == .release(1))
    }
}
