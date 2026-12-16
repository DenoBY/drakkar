import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// What a machine keeps of its automations' changes for the window: who saved a version that waits for Allow, and
/// which versions the window and the scheduler told of.
@Suite(.hangGuard)
struct AutomationAuthorsTests {
    @Test func theHostNamesTheAgentOfTheVersionItSavedOnly() async throws {
        let machine = try await AutomationMoveTests.Machine.start()
        let automation = Automation(id: UUID(), name: "Disk watch")
        let proposed = try await machine.automations.propose(automation, prompt: "Look.")
        let id = try #require(proposed.automation?.id)
        let hash = try #require(proposed.allowRequest?.hash)
        let author = AgentChangeAuthor(agent: .claude, place: "sundial", savedAt: Date(timeIntervalSince1970: 1e9))
        try machine.places.agentChanges.update { $0.noteSave(ofAutomation: id, hash: hash, by: author, known: [id]) }
        #expect(await machine.automations.authors(of: [id: hash]) == [id: author])
        // A later version, saved by anything else, is a change from outside.
        #expect(await machine.automations.authors(of: [id: "other"]).isEmpty)
        await machine.client.disconnect()
    }

    @Test func theWindowsNoteAndTheSchedulersCountAsTold() async throws {
        let machine = try await AutomationMoveTests.Machine.start()
        let first = UUID()
        let second = UUID()
        let versions = [first: "a", second: "b"]
        #expect(await machine.automations.told(versions, includingScheduler: true) == [])
        try await machine.automations.noteTold(first, hash: "a")
        #expect(await machine.automations.told(versions, includingScheduler: false) == [first])
        // What the scheduler told while no window was there counts only for the window's first look.
        try machine.places.changeNotices.update { $0[second] = "b" }
        #expect(await machine.automations.told(versions, includingScheduler: false) == [first])
        #expect(await machine.automations.told(versions, includingScheduler: true) == [first, second])
        await machine.client.disconnect()
    }

    @Test func aReaderLeavesAnOlderFileOfAgentChangesToTheWriterThatSetsItAsideUnderTheLock() async throws {
        let folder = try TempFolder()
        let places = AutomationPlaces(folder: folder.url)
        let file = places.agentChanges.url
        let older = Data(#"{"version":0,"automations":{}}"#.utf8)
        try older.write(to: file)
        let id = UUID()
        let author = AgentChangeAuthor(agent: .claude, place: "sundial", savedAt: Date(timeIntervalSince1970: 1e9))

        #expect(places.agentChanges.read().authors(ofAutomations: [id: "a"]).isEmpty)
        #expect(try Data(contentsOf: file) == older, "Only a writer, under the lock, sets the file aside")

        try places.agentChanges.update { $0.noteSave(ofAutomation: id, hash: "a", by: author, known: [id]) }
        let aside = file.deletingLastPathComponent().appending(path: "agent-changes.v0.old.json")
        #expect(try Data(contentsOf: aside) == older)
        #expect(places.agentChanges.read().authors(ofAutomations: [id: "a"]) == [id: author])
    }
}
