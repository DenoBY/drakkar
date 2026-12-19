import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `agent.tool` says what the call is by one case, and keeps the keys Mac and host sent before.
struct ToolContextTests {
    private static let listed = [ListedProject(name: "shop", root: "/projects/shop")]
    private static let automation = AutomationToolFacts(
        machine: AutomationToolFacts.Machine(id: "srv", name: "Server"),
        projects: listed,
        takenNames: ["Nightly"]
    )
    private static let rows = WorkspaceRowsFacts(rows: [], creating: [], reservedNames: ["a"], reservedBranches: [])
    private static let settings = SettingsToolFacts(projects: ["/projects/shop": .init(machines: ["Mac", "Server"])])
    private static let creation = CreationToolFacts(canCreate: true, branchTypes: ["feature"], names: ["fix-it"])
    private static let change = WorkspaceChangeFacts(workspace: "fix-it")
    private static let info = WorkspaceInfoFacts(syncsFiles: true)
    private static let backlog = BacklogToolFacts(projects: listed, open: nil)
    private static let applied = WorkspaceToolApplied(id: UUID(), outcome: .stillRuns)
    private static let connection = ConnectionToolFacts(users: [ConnectionUser(name: "Nightly", projectPath: "/p")])
    private static let usersWire: JSONValue = [["name": "Nightly", "projectPath": "/p"]]

    private static func json(_ value: some Encodable) throws -> JSONValue {
        try RPCCoding.decode(JSONValue.self, from: try RPCCoding.encode(value))
    }

    private static func params(_ context: ToolContext) -> AgentToolParams {
        AgentToolParams(agentID: "pane", tool: "tool", arguments: ["a": 1], context: context)
    }

    /// The call as Mac and host sent it before, with `facts` beside the pane, the tool and its arguments.
    private static func earlier(_ facts: [String: JSONValue]) -> JSONValue {
        .object(facts.merging(["agentID": "pane", "tool": "tool", "arguments": ["a": 1]]) { $1 })
    }

    /// The automation facts as they went before, with whose agent calls.
    private static func earlierAutomation(inScratch: Bool) throws -> JSONValue {
        guard case .object(var fields) = try json(automation) else { return .null }
        fields["inScratch"] = .bool(inScratch)
        return .object(fields)
    }

    private static func cases() throws -> [(ToolContext, JSONValue)] {
        [
            (.agent, earlier([:])),
            (.pane(.automation(automation)), earlier(["automation": try earlierAutomation(inScratch: false)])),
            (.pane(.flow), earlier(["flow": ["inScratch": false]])),
            (.pane(.settings(settings, rows: nil)), earlier(["settings": try json(settings)])),
            (
                .pane(.settings(settings, rows: rows)),
                earlier(["settings": try json(settings), "rows": try json(rows)])
            ),
            (.pane(.workspaceInfo(info)), earlier(["workspaceInfo": try json(info)])),
            (.pane(.rows(rows)), earlier(["rows": try json(rows)])),
            (
                .pane(.creation(creation, rows: rows)),
                earlier(["creation": try json(creation), "rows": try json(rows)])
            ),
            (.pane(.change(change, rows: nil)), earlier(["change": try json(change)])),
            (.pane(.change(change, rows: rows)), earlier(["change": try json(change), "rows": try json(rows)])),
            (.scratch(.automation(automation)), earlier(["automation": try earlierAutomation(inScratch: true)])),
            (
                .scratch(.flow(chosenBy: ["default": ["shop"]])),
                earlier(["flow": ["inScratch": true, "chosenBy": ["default": ["shop"]]]])
            ),
            (.scratch(.backlog(backlog)), earlier(["backlog": try json(backlog)])),
            (.pane(.connection(connection)), earlier(["connection": ["inScratch": false, "users": usersWire]])),
            (.pane(.connection(ConnectionToolFacts(users: nil))), earlier(["connection": ["inScratch": false]])),
            (
                .scratch(.connection(connection, folder: "/scratch")),
                earlier(["connection": ["inScratch": true, "folder": "/scratch", "users": usersWire]])
            ),
            (.applied(applied, rows: nil), earlier(["applied": try json(applied)])),
            (.applied(applied, rows: rows), earlier(["applied": try json(applied), "rows": try json(rows)])),
        ]
    }

    @Test("Each case goes as the keys sent before, and reads back as itself")
    func roundTrip() throws {
        for (context, wire) in try Self.cases() {
            let params = Self.params(context)
            #expect(try Self.json(params) == wire, "\(context)")
            let read = try RPCCoding.decode(AgentToolParams.self, from: try RPCCoding.encode(wire))
            #expect(read == params, "\(context)")
        }
    }

    @Test("A window's call that claims Scratch reads as Scratch's whatever else it carries")
    func scratchWins() throws {
        let wire = Self.earlier([
            "flow": ["inScratch": true, "chosenBy": [:]], "rows": try Self.json(Self.rows),
        ])
        let read = try RPCCoding.decode(AgentToolParams.self, from: try RPCCoding.encode(wire))
        #expect(read.context == .scratch(.flow(chosenBy: [:])))
    }
}
