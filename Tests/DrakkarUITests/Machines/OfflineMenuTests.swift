import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// The menus of a place whose server does not answer.
@MainActor
struct OfflineMenuTests {
    private let marks: MachineMarks = {
        let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
        let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
        let marks = MachineMarks(machines: MachinesModel(thisMac: thisMac, servers: [home]))
        marks.places[.branch("/home/me/sundial")] = "home"
        return marks
    }()

    private static func titles(_ entries: [MenuEntry]) -> [String] {
        entries.map { entry in
            switch entry {
            case .item(let item): item.title
            case .divider: "—"
            default: "?"
            }
        }
    }

    @Test("A menu that ends on a divider, as the branch menu without its branches, gets one divider over the reason")
    func oneDividerOverTheReason() {
        let entries: [MenuEntry] = [.item(MenuItem("New branch…")), .divider]
        let offline = marks.offlineEntries(entries, for: .branch("/home/me/sundial"))
        #expect(Self.titles(offline) == ["New branch…", "—", "home is offline since 14:02"])
        #expect(
            offline.allSatisfy { entry in
                if case .item(let item) = entry { return !item.isEnabled }
                return true
            }
        )
    }

    @Test("Rollback controls of an offline place say since when its server does not answer")
    func refusalNamesTheServerAndTheTime() {
        #expect(OfflineMachine(name: "home", since: "14:02").refusal == "home is offline since 14:02")
    }
}
