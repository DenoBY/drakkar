import DrakkarModel
import Foundation
import Testing

@Suite("What a new workspace's setup does under the user's answers")
struct SetupGateTests {
    private static let root = URL(filePath: "/tmp/project", directoryHint: .isDirectory)
    private static let commands = WorkspaceCommands(setup: "make setup", teardown: nil)

    private static func start(_ commands: WorkspaceCommands?, request: UUID? = nil) -> WorkspaceCommandStart {
        WorkspaceCommandStart(text: "make setup", approvable: commands, origin: .repository, request: request)
    }

    @Test("The user's own commands and approved ones run; neither approved nor skipped wait")
    func runsAndWaits() {
        var preferences = ProjectPreferences(root: Self.root)
        #expect(preferences.setupGate(for: Self.start(nil), asked: []) == .runs)
        #expect(preferences.setupGate(for: Self.start(Self.commands), asked: []) == .waits)
        preferences.approvedCommands = [Self.commands]
        #expect(preferences.setupGate(for: Self.start(Self.commands), asked: [Self.commands]) == .runs)
    }

    @Test("Skipped commands do not run, unless a question about them is open again: then they join it")
    func skipped() {
        var preferences = ProjectPreferences(root: Self.root)
        preferences.skippedCommands = [Self.commands]
        #expect(preferences.setupGate(for: Self.start(Self.commands), asked: []) == .skips)
        #expect(preferences.setupGate(for: Self.start(Self.commands), asked: [Self.commands]) == .waits)
    }

    @Test("What an agent's request adds waits though approved before, and does not run once skipped")
    func requested() {
        var preferences = ProjectPreferences(root: Self.root, approvedCommands: [Self.commands])
        let start = Self.start(Self.commands, request: UUID())
        #expect(preferences.setupGate(for: start, asked: []) == .waits)
        preferences.skippedCommands = [Self.commands]
        #expect(preferences.setupGate(for: start, asked: []) == .skips)
    }
}
