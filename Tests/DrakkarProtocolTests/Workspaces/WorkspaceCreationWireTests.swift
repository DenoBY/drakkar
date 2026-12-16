import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `workspace.create` with the setup on the host stays additive: each side reads what the other side of another build
/// sends.
@Suite("Creation with its setup on the wire")
struct WorkspaceCreationWireTests {
    private static let project = URL(filePath: "/projects/app/", directoryHint: .isDirectory)

    private static func call(setup: CreationSetup?) -> WorkspaceCall {
        .create(
            project: project,
            layout: WorktreeLayout(root: nil, repoKey: "app", inRepositoryFolder: ".worktrees"),
            options: WorkspaceOptions(name: "ws-1", base: "main"),
            preferences: ProjectPreferences(root: project),
            setup: setup
        )
    }

    private static let prepared = PreparedWorkspace(
        workspace: Workspace(
            name: "ws-1",
            path: URL(filePath: "/projects/app/.worktrees/ws-1/", directoryHint: .isDirectory),
            branch: "ws-1",
            isMain: false
        ),
        ports: PortBlock(base: 41_000, count: 10),
        copied: CopyProgress(files: 2, bytes: 10)
    )

    /// The lines of the answer as a host before the setup on the host wrote them.
    private typealias OlderLine = CreationLine<WorkspaceCreationEvent, PreparedWorkspace, WorktreeError>

    @Test("A creation without its setup goes out as before, and an older client's call reads with none")
    func callWithoutSetupReadsAsBefore() throws {
        let older = try RPCCoding.encode(Self.call(setup: nil))
        #expect(String(bytes: older, encoding: .utf8)?.contains("setup") == false)
        #expect(try RPCCoding.decode(WorkspaceCall.self, from: older) == Self.call(setup: nil))

        let asked = Self.call(setup: CreationSetup(id: UUID()))
        #expect(try RPCCoding.decode(WorkspaceCall.self, from: try RPCCoding.encode(asked)) == asked)
    }

    /// The outcome of a line, `nil` for any other line.
    private func outcome(of line: [UInt8]) throws -> MadeWorkspace? {
        guard case .done(let made) = try RPCCoding.decode(WorkspaceCreationLine.self, from: line) else { return nil }
        return made
    }

    @Test("An older host's outcome reads as a workspace it did not set up; a newer one's reads with the setup")
    func outcomeReadsEitherWay() throws {
        let older = try RPCCoding.encode(OlderLine.done(Self.prepared))
        #expect(try outcome(of: older) == MadeWorkspace(prepared: Self.prepared))

        let run = WorkspaceCommandRun(
            command: "make",
            started: Date(timeIntervalSince1970: 1_000),
            duration: 1,
            result: .succeeded,
            output: "built"
        )
        let setUp = MadeWorkspace(
            prepared: Self.prepared,
            setup: MadeSetup(ran: RanScript(outcome: .finished(ProcessResult(status: 0)), run: run))
        )
        let newer = try RPCCoding.encode(WorkspaceCreationLine.done(setUp))
        #expect(try outcome(of: newer) == setUp)
        // A project without a setup is told so, not taken for a host that ran none.
        let none = MadeWorkspace(prepared: Self.prepared, setup: MadeSetup(ran: nil))
        #expect(try outcome(of: try RPCCoding.encode(WorkspaceCreationLine.done(none))) == none)
        guard case .done(let asBefore) = try RPCCoding.decode(OlderLine.self, from: newer) else {
            Issue.record("expected the outcome")
            return
        }
        #expect(asBefore == Self.prepared)
    }
}
