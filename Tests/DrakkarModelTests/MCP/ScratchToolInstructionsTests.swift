import Testing

@testable import DrakkarModel

@Suite("What the agent of Scratch is told")
struct ScratchToolInstructionsTests {
    private static let away =
        "You are running inside Drakkar, in Scratch: away from any project, so there is no \"this project\" here and "
        + "Drakkar has no workspaces for you."

    @Test("On the Mac: the automations, the connections, the flows and the backlogs, the projects, then the guide")
    func mac() {
        let instructions = ScratchToolInstructions(
            machine: .mac,
            hasAutomationTools: true,
            hasConnectionTools: true,
            hasProjectTools: true,
            projects: [ListedProject(name: "shop", root: "/p/shop")],
            connections: [ConnectionCatalog.Entry(name: "prod", kind: .ssh)]
        )
        let lines = instructions.text.split(separator: "\n").map(String.init)
        #expect(
            lines.first
                == Self.away + " Drakkar's tools reach all the automations of this Mac, its connections, the flows and "
                + "the backlog of any project. The projects: shop."
        )
        #expect(lines[1] == WorkspaceToolInstructions.automationGuideLine)
        #expect(lines.last == "- prod (SSH)")
    }

    @Test("On a server with only the connection tools: their machine, no projects and no guide")
    func server() {
        let instructions = ScratchToolInstructions(
            machine: .server,
            hasAutomationTools: false,
            hasConnectionTools: true,
            hasProjectTools: false,
            projects: nil,
            connections: []
        )
        #expect(instructions.text == Self.away + " Drakkar's tools reach the connections of this server.")
    }
}
