import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

struct AutomationStateFileTests {
    private static let author = AgentChangeAuthor(
        agent: .claude,
        place: "sundial",
        savedAt: Date(timeIntervalSince1970: 1e9)
    )

    @Test("A reader leaves an older file of agent changes to the writer that sets it aside under the lock")
    func readerLeavesOlder() async throws {
        let temp = try TempFolder()
        let changes = SharedAutomationFiles(folder: temp.url).agentChanges
        let older = Data(#"{"version":0,"automations":{}}"#.utf8)
        try older.write(to: changes.url)
        let id = UUID()

        #expect(changes.read().authors(ofAutomations: [id: "a"]).isEmpty)
        #expect(try Data(contentsOf: changes.url) == older)

        try await changes.updateHoldingLock {
            $0.noteSave(ofAutomation: id, hash: "a", by: Self.author, known: [id])
        }
        let aside = temp.url.appending(path: "agent-changes.v0.old.json")
        #expect(try Data(contentsOf: aside) == older)
        #expect(changes.read().authors(ofAutomations: [id: "a"]) == [id: Self.author])
    }

    @Test("A broken file reads as empty and is set aside by the change that writes over it")
    func brokenSetAside() throws {
        let temp = try TempFolder()
        let notices = SharedAutomationFiles(folder: temp.url).changeNotices
        let id = UUID()
        try temp.write("not json", to: "automation-change-notices.json")

        #expect(notices.read()[id] == nil)
        try notices.update { $0[id] = "h1" }
        #expect(notices.read()[id] == "h1")
        let aside = temp.url.appending(path: "automation-change-notices.broken.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json")
    }

    @Test("A newer file reads as empty and is not written over")
    func newerKept() throws {
        let temp = try TempFolder()
        let notices = SharedAutomationFiles(folder: temp.url).appChangeNotices
        let newer = #"{"hashes":{},"version":2}"#
        let file = try temp.write(newer, to: "automation-app-change-notices.json")

        #expect(notices.read().hashes.isEmpty)
        #expect(throws: AutomationStoreError.self) { try notices.update { $0[UUID()] = "h1" } }
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
    }

    @Test("The window's note counts as told by the app only, the scheduler's as told by the program only")
    func changeLog() throws {
        let temp = try TempFolder()
        let log = AutomationChangeLog(folder: temp.url)
        let first = UUID()
        let second = UUID()
        #expect(!log.toldByApp(first, hash: "a") && !log.toldByProgram(first, hash: "a"))

        try log.noteToldByApp(first, hash: "a")
        try SharedAutomationFiles(folder: temp.url).changeNotices.update { $0[second] = "b" }

        #expect(log.toldByApp(first, hash: "a") && !log.toldByProgram(first, hash: "a"))
        #expect(!log.toldByApp(first, hash: "other"))
        #expect(log.toldByProgram(second, hash: "b") && !log.toldByApp(second, hash: "b"))
    }
}
