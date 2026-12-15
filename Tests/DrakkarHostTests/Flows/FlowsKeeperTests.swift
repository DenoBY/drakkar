import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// The copy of the Mac's flows and the agents' proposals a server keeps in its data folder.
@Suite("Flows kept on a host")
struct FlowsKeeperTests {
    private static let line = FlowLine(
        id: "tests",
        title: "Tests",
        kind: .finishCheck(FlowFinishCheck(action: .command("swift test"), timeLimit: .seconds(30)))
    )
    private static let copy = FlowsCopy(
        flows: [Flow(slug: "default", name: "Default", lines: [line])],
        awaiting: [FlowLineRef(flow: "default", line: "tests")],
        defaultFlow: "default"
    )
    private static let proposal = FlowProposal(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111111") ?? UUID(),
        agent: .claude,
        agentID: "pane-1",
        workspace: AgentWorkspace(project: "/p", folder: "/p"),
        at: Timestamp(rawValue: 1_000),
        change: .deleteLine(flow: "default", id: "tests")
    )

    private func folder() throws -> URL {
        try LocalDisk().makeFolder(named: "drakkar-flows-kept")
    }

    @Test("A host started again has the copy and the proposals it kept, in files of version 1")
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
            #expect(stated == .number(1), "\(name)")
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)
            #expect(attributes[.posixPermissions] as? Int == 0o600, "\(name)")
        }
    }

    @Test("A sample file of version 1 reads, and is written back the same")
    func sampleFiles() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        struct ProposalsFile: Codable, Equatable {
            var version: Int
            var proposals: [FlowProposal]
        }
        let sample = try encoder.encode(ProposalsFile(version: 1, proposals: [Self.proposal]))
        try sample.write(to: folder.appending(path: FlowsKeeper.proposalsFileName))
        var keeper = FlowsKeeper(folder: folder, log: DrakkarLog.silent)
        #expect(keeper.proposals == [Self.proposal])
        #expect(keeper.take([UUID()]).isEmpty)
        _ = keeper.keep(Self.proposal)
        _ = keeper.take([Self.proposal.id])
        _ = keeper.keep(Self.proposal)
        #expect(try Data(contentsOf: folder.appending(path: FlowsKeeper.proposalsFileName)) == sample)
    }

    @Test("A file from a newer Drakkar is neither read nor written over; a broken one is set aside")
    func newerAndBroken() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let newer = Data(#"{"version": 2, "copy": {"future": true}}"#.utf8)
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
