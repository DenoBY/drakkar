import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// The copy of the Mac's flows and the agents' proposals a server keeps in its data folder.
@Suite("Flows kept on a host")
struct FlowsKeeperTests {
    private static let line = FlowLine(
        FlowPlace(agent: .claude, kind: .hook, name: "tests"),
        text: #"{"hooks": {"Stop": []}}"#
    )
    private static let copy = FlowsCopy(
        flows: [Flow(slug: "default", name: "Default", lines: [line])],
        awaiting: [FlowLineRef(flow: "default", line: line.id)],
        defaultFlow: "default"
    )
    private static let proposal = FlowProposal(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111111") ?? UUID(),
        agent: .claude,
        agentID: "pane-1",
        workspace: AgentWorkspace(project: "/p", folder: "/p"),
        at: Timestamp(rawValue: 1_000),
        change: .deleteFile(flow: "default", path: "claude/hooks/tests")
    )

    private func folder() throws -> URL {
        try LocalDisk().makeFolder(named: "drakkar-flows-kept")
    }

    @Test("A host started again has the copy and the proposals it kept, in files of version 2")
    func keptAcrossRuns() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var keeper = FlowsKeeper(folder: folder, log: DrakkarLog.silent)
        keeper.keep(Self.copy)
        #expect(keeper.keep(Self.proposal).isEmpty)

        let again = FlowsKeeper(folder: folder, log: DrakkarLog.silent)
        #expect(again.copy == Self.copy)
        #expect(again.proposals == [Self.proposal])
        for name in [FlowsKeeper.copyFileName, FlowsKeeper.proposalsFileName] {
            let data = try Data(contentsOf: folder.appending(path: name))
            let stated = try JSONDecoder().decode([String: JSONValue].self, from: data)["version"]
            #expect(stated == .number(2), "\(name)")
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)
            #expect(attributes[.posixPermissions] as? Int == 0o600, "\(name)")
        }
    }

    @Test("A sample file reads, and is written back the same")
    func sampleFiles() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        struct ProposalsFile: Codable, Equatable {
            var version: Int
            var proposals: [FlowProposal]
        }
        let sample = try encoder.encode(ProposalsFile(version: 2, proposals: [Self.proposal]))
        try sample.write(to: folder.appending(path: FlowsKeeper.proposalsFileName))
        var keeper = FlowsKeeper(folder: folder, log: DrakkarLog.silent)
        #expect(keeper.proposals == [Self.proposal])
        #expect(keeper.take([UUID()]).isEmpty)
        _ = keeper.keep(Self.proposal)
        _ = keeper.take([Self.proposal.id])
        _ = keeper.keep(Self.proposal)
        #expect(try Data(contentsOf: folder.appending(path: FlowsKeeper.proposalsFileName)) == sample)
    }

    @Test("Of the proposals before flows were folders, changes of lines wait to be refused, the others as they were")
    func outdatedProposals() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let head = #""agent": "claude", "agentID": "pane-1", "at": 1000"#
        let old = """
            {"version": 1, "proposals": [
              {"id": "11111111-1111-4111-8111-111111111111", \(head),
               "change": {"saveLine": {"flow": "default", "line": {"id": "a", "title": "A", "enabled": true, "about": "",
                 "kind": {"rule": {"text": "x"}}}}}},
              {"id": "22222222-2222-4222-8222-222222222222", \(head),
               "change": {"saveSet": {"flow": "default", "set": {"id": "a", "name": "A", "about": "", "enabled": true}}}},
              {"id": "33333333-3333-4333-8333-333333333333", \(head), "change": {"createFlow": {"name": "Mine"}}}
            ]}
            """
        try Data(old.utf8).write(to: folder.appending(path: FlowsKeeper.proposalsFileName))
        try Data(#"{"version": 1, "copy": {"flows": []}}"#.utf8)
            .write(to: folder.appending(path: FlowsKeeper.copyFileName))
        let keeper = FlowsKeeper(folder: folder, log: DrakkarLog.silent)
        #expect(keeper.proposals.map(\.change) == [.outdated, .outdated, .createFlow(name: "Mine")])
        #expect(keeper.copy == nil)
    }

    @Test("A file from a newer Drakkar is neither read nor written over; a broken one is set aside")
    func newerAndBroken() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let newer = Data(#"{"version": 3, "copy": {"future": true}}"#.utf8)
        let copyFile = folder.appending(path: FlowsKeeper.copyFileName)
        try newer.write(to: copyFile)
        let proposalsFile = folder.appending(path: FlowsKeeper.proposalsFileName)
        try Data("not json".utf8).write(to: proposalsFile)

        var keeper = FlowsKeeper(folder: folder, log: DrakkarLog.silent)
        #expect(keeper.copy == nil)
        #expect(keeper.proposals.isEmpty)
        keeper.keep(Self.copy)
        #expect(keeper.copy == Self.copy)
        #expect(try Data(contentsOf: copyFile) == newer)
        let broken = folder.appending(path: "flow-proposals.broken.json")
        #expect(try Data(contentsOf: broken) == Data("not json".utf8))
        _ = keeper.keep(Self.proposal)
        #expect(FlowsKeeper(folder: folder, log: DrakkarLog.silent).proposals == [Self.proposal])
    }

    @Test("An agent that asks again and again with no Mac keeps the newest proposals")
    func proposalLimit() {
        var keeper = FlowsKeeper(folder: nil, log: DrakkarLog.silent)
        var first: FlowProposal?
        for index in 0...FlowsKeeper.proposalLimit {
            var proposal = Self.proposal
            proposal.id = UUID()
            proposal.change = .createFlow(name: "Flow \(index)")
            if index == 0 { first = proposal }
            let dropped = keeper.keep(proposal)
            #expect(dropped.map(\.id) == (index == FlowsKeeper.proposalLimit ? [first?.id].compactMap { $0 } : []))
        }
        #expect(keeper.proposals.count == FlowsKeeper.proposalLimit)
    }
}
