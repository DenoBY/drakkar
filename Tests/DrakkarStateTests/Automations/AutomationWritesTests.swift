import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What the panel's head was told, in order.
@MainActor
private final class Told {
    var problems: [String?] = []

    func writes(_ fixture: AutomationsFixture) -> AutomationWrites {
        AutomationWrites(edits: AutomationFolderEdits(automations: fixture.automations) { _ in [] }) { [self] in
            problems.append($0)
        }
    }
}

@MainActor
@Suite("The writes of Settings › Automations, one after another", .hangGuard)
struct AutomationWritesTests {
    private struct Refused: Error, CustomStringConvertible {
        var description: String { "Couldn’t save: refused" }
    }

    @Test("A second write waits for the first, and sees what the first did after its await")
    func inTurn() async throws {
        let fixture = try AutomationsFixture()
        let writes = Told().writes(fixture)
        let gate = Latch()
        var steps: [String] = []
        var isWritten = false

        writes.perform {
            steps.append("first starts")
            await gate.wait()
            isWritten = true
            steps.append("first ends")
        }
        let second = writes.perform {
            steps.append(isWritten ? "second sees the first" : "second ran early")
        }
        gate.open()
        await second.value
        #expect(steps == ["first starts", "first ends", "second sees the first"])
    }

    @Test("What a write throws is told in the panel's head; the next write takes it away as it starts")
    func problem() async throws {
        let fixture = try AutomationsFixture()
        let told = Told()
        let writes = told.writes(fixture)

        await writes.perform { throw Refused() }.value
        await writes.perform {}.value
        #expect(told.problems.count == 3)
        #expect(told.problems.first == .some(nil))
        #expect(told.problems.dropFirst().first == .some(ErrorText.of(Refused())))
        #expect(told.problems.last == .some(nil))
    }

    @Test("+ Add makes the automation, the page reads the folders again, then the new one is selected")
    func add() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let writes = Told().writes(fixture)
        var steps: [String] = []
        var selected: String?

        await writes.add(
            on: nil,
            reload: { steps.append("reload") },
            select: { slug in
                steps.append("select")
                selected = slug
            }
        ).value
        #expect(steps == ["reload", "select"])
        let slug = try #require(selected)
        #expect(fixture.automations.entry(slug: slug)?.automation?.schedule == .manual)
    }

    @Test("A write queued while + Add runs starts once the new automation is selected")
    func addThenWrite() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let writes = Told().writes(fixture)
        var selected: String?
        var seen: String??

        writes.add(on: nil, reload: {}, select: { selected = $0 })
        await writes.perform { seen = .some(selected) }.value
        #expect(seen != nil)
        #expect(seen == .some(selected))
        #expect(selected != nil)
    }
}
