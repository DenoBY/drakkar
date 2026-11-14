import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import Foundation
import Observation
import Testing

@testable import DrakkarMachineLink

/// A screen that asks a server before it answers: it is told the server is being connected or out of reach, and once
/// it answers, from the machine store's reach rather than a timer.
@MainActor
@Suite(.hangGuard)
struct ServerAnswerWaitTests {
    /// Why the link failed, as the machine list would tell it.
    @Observable
    @MainActor
    final class Failure {
        var reason: String?
    }

    let store = MachineStore(
        thisMac: LocalHost(hostId: HostID(rawValue: "mac"), build: "100") {
            InMemoryTransport.pair().client
        }
    )
    let failure = Failure()
    let reach = ServerReach(hostId: HostID(rawValue: "hardbox"), home: URL(filePath: "/home/dev/"))

    func wait() -> ServerAnswerWait {
        ServerAnswerWait { [store, failure] name in
            if let reach = store.reached[name] { return .reached(reach) }
            return failure.reason.map(ServerAnswer.unreachable) ?? .connecting
        }
    }

    @Test func aScreenOpenedBeforeItsServerAnswersIsToldOnceItDoes() async {
        let answers = wait()
        var told: [ServerAnswer] = []
        answers.follow("HardBox") { told.append($0) }
        #expect(told == [.connecting])
        store.noteReached("HardBox", reach)
        #expect(await eventually { told == [.connecting, .reached(reach)] })
        // Answered: what changes later is no longer told.
        store.noteUnreached("HardBox")
        store.noteReached("HardBox", reach)
        await Task.yield()
        #expect(told == [.connecting, .reached(reach)])
    }

    @Test func aFailedConnectionIsToldAndTheWaitGoesOnUntilItAnswers() async {
        let answers = wait()
        var told: [ServerAnswer] = []
        answers.follow("HardBox") { told.append($0) }
        failure.reason = "No connection since 14:02."
        #expect(await eventually { told.last == .unreachable("No connection since 14:02.") })
        failure.reason = nil
        #expect(await eventually { told.last == .connecting })
        store.noteReached("HardBox", reach)
        #expect(await eventually { told.last == .reached(reach) })
    }

    @Test func aCallLeftUnansweredWaitsForTheReachToChangeAndANewFollowEndsTheLast() async {
        store.noteReached("HardBox", reach)
        let answers = wait()
        var told: [ServerAnswer] = []
        // The reach it already had is not told again: the call through it went unanswered.
        answers.follow("HardBox", afterChange: true) { told.append($0) }
        #expect(told.isEmpty)
        store.noteUnreached("HardBox")
        #expect(await eventually { told == [.connecting] })
        var other: [ServerAnswer] = []
        answers.follow("dev-1") { other.append($0) }
        store.noteReached("HardBox", reach)
        store.noteReached("dev-1", reach)
        #expect(await eventually { other.last == .reached(reach) })
        #expect(other.first == .connecting)
        #expect(told == [.connecting])
    }
}
