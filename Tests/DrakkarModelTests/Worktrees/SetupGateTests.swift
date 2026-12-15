import DrakkarModel
import Foundation
import Testing

@Suite("What a new workspace's setup does under the user's answers")
struct SetupGateTests {
    private static let root = URL(filePath: "/tmp/project", directoryHint: .isDirectory)
    private static let commands = WorkspaceCommands(setup: "make setup", teardown: nil)

    @Test("The user's own commands and approved ones run; neither approved nor skipped wait")
    func runsAndWaits() {
        var preferences = ProjectPreferences(root: Self.root)
        #expect(preferences.setupGate(for: nil, asked: []) == .runs)
        #expect(preferences.setupGate(for: Self.commands, asked: []) == .waits)
        preferences.approvedCommands = [Self.commands]
        #expect(preferences.setupGate(for: Self.commands, asked: [Self.commands]) == .runs)
    }

    @Test("Skipped commands do not run, unless a question about them is open again: then they join it")
    func skipped() {
        var preferences = ProjectPreferences(root: Self.root)
        preferences.skippedCommands = [Self.commands]
        #expect(preferences.setupGate(for: Self.commands, asked: []) == .skips)
        #expect(preferences.setupGate(for: Self.commands, asked: [Self.commands]) == .waits)
    }
}
