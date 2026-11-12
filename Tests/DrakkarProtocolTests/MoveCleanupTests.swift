import DrakkarProtocol
import Foundation
import Testing

/// What ``MoveCleanup`` does with a move from what each machine's journal says of it.
@Suite
struct MoveCleanupTests {
    private static let id = UUID()

    private static func status(_ role: MoveStatus.Role, _ step: MoveStatus.Step) -> MoveStatus {
        MoveStatus(id: id, role: role, step: step, workspace: URL(filePath: "/w"))
    }

    @Test(arguments: [false, true])
    func aMoveTheTargetTookFinishesUnlessTheSourceMayStillKeepItsCopy(everyMachine: Bool) {
        let committed = Self.status(.target, .committed)
        #expect(
            MoveCleanup.step(source: Self.status(.source, .packed), target: committed, everyMachine: everyMachine)
                == .finish
        )
        #expect(
            MoveCleanup.step(source: Self.status(.source, .released), target: committed, everyMachine: false)
                == .finish
        )
        #expect(
            MoveCleanup.step(source: nil, target: committed, everyMachine: everyMachine)
                == (everyMachine ? .finish : .wait)
        )
        // The source released it: the target took it, wherever it is.
        #expect(
            MoveCleanup.step(source: Self.status(.source, .released), target: nil, everyMachine: everyMachine)
                == .finish
        )
    }

    @Test(arguments: [false, true])
    func aMoveNothingTookIsTakenBack(everyMachine: Bool) {
        for step in [MoveStatus.Step.checked, .unpacked, .verified] {
            #expect(
                MoveCleanup.step(source: nil, target: Self.status(.target, step), everyMachine: everyMachine)
                    == .takeBack
            )
            #expect(
                MoveCleanup.step(
                    source: Self.status(.source, .packed),
                    target: Self.status(.target, step),
                    everyMachine: everyMachine
                ) == .takeBack
            )
        }
        // The source alone: the target may have taken it on a machine not listed.
        #expect(
            MoveCleanup.step(source: Self.status(.source, .packed), target: nil, everyMachine: everyMachine)
                == (everyMachine ? .takeBack : .wait)
        )
        #expect(MoveCleanup.step(source: nil, target: nil, everyMachine: everyMachine) == .wait)
    }
}
