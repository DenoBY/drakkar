import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The \"+\" menu: a section per place")
struct NewTabMenuTests {
    private static let order = ["This Mac", "HardBox", "dev-1"]

    private static func section(
        _ machine: String,
        branch: String,
        refusal: String? = nil,
        isHere: Bool = false,
        agents: [AgentKind] = [.claude],
        opened: @escaping (String, AgentKind) -> Void = { _, _ in }
    ) -> NewTabSection {
        NewTabSection(
            title: machine,
            place: branch,
            icon: .branch,
            refusal: refusal,
            isHere: isHere,
            agents: agents
        ) { kind in opened(machine, kind) }
    }

    private static func headers(_ entries: [MenuEntry]) -> [String] {
        entries.compactMap { entry in
            if case .header(let title, _, _, _, let trailing) = entry { "\(title) \(trailing ?? "")" } else { nil }
        }
    }

    private static func items(_ entries: [MenuEntry]) -> [MenuItem] {
        entries.compactMap { entry in
            if case .item(let item) = entry { item } else { nil }
        }
    }

    @Test("This Mac first, then the servers as Settings › Machines lists them, wherever the user is")
    func sectionOrder() {
        let entries = NewTabMenu.entries(
            [
                Self.section("dev-1", branch: "main"),
                Self.section("HardBox", branch: "feature/x", isHere: true),
                Self.section("This Mac", branch: "master"),
            ],
            order: Self.order
        )
        #expect(Self.headers(entries) == ["THIS MAC master", "HARDBOX feature/x", "DEV-1 main"])
        let dividers = entries.filter { if case .divider = $0 { true } else { false } }
        #expect(dividers.count == 2)
        if case .header = entries.first {} else { Issue.record("The menu starts with This Mac's header") }
    }

    @Test("Claude and Shell in each section, the digits running on through the sections")
    func digitsRunOn() {
        var opened: [String] = []
        let entries = NewTabMenu.entries(
            [
                Self.section("HardBox", branch: "feature/x") { opened.append("\($0) \($1.name)") },
                Self.section("This Mac", branch: "master") { opened.append("\($0) \($1.name)") },
            ],
            order: Self.order
        )
        let items = Self.items(entries)
        #expect(items.map(\.title) == ["Claude", "Shell", "Claude", "Shell"])
        #expect(items.map(\.key) == ["1", "2", "3", "4"])
        #expect(items.map(\.accessKey) == ["1", "2", "3", "4"])
        #expect(items.allSatisfy { $0.isEnabled })
        items[3].action?()
        items[0].action?()
        #expect(opened == ["HardBox shell", "This Mac claude"])
    }

    @Test("The main agent first, Shell last; a server lists only its own agents, the digits running on")
    func agentsOfEachSection() {
        let entries = NewTabMenu.entries(
            [
                Self.section("This Mac", branch: "master", isHere: true, agents: [.codex, .claude]),
                Self.section("HardBox", branch: "main", agents: [.claude]),
            ],
            order: Self.order
        )
        let items = Self.items(entries)
        #expect(items.map(\.title) == ["Codex", "Claude", "Shell", "Claude", "Shell"])
        #expect(items.map(\.key) == ["1", "2", "3", "4", "5"])
        #expect(items.map(\.isReturnDefault) == [true, false, false, false, false])
    }

    @Test("A server offline keeps its place: grey rows and digits, its refusal in their tooltip, the branch last known")
    func offlineServer() {
        let refusal = "HardBox is offline since 22:53"
        let entries = NewTabMenu.entries(
            [
                Self.section("This Mac", branch: "master"),
                Self.section("HardBox", branch: "feature/x", refusal: refusal),
            ],
            order: Self.order
        )
        #expect(Self.headers(entries) == ["THIS MAC master", "HARDBOX feature/x"])
        let items = Self.items(entries)
        #expect(items.map(\.key) == ["1", "2", "3", "4"])
        #expect(items.map(\.isEnabled) == [true, true, false, false])
        #expect(items.map(\.hint) == [nil, nil, refusal, refusal])
    }

    @Test("↵ opens the main agent on the machine of the place shown, or on the first that answers when it does not")
    func returnDefault() {
        func returnMachine(here: String, offline: Set<String>) -> [String] {
            let entries = NewTabMenu.entries(
                ["This Mac", "HardBox", "dev-1"].map { name in
                    Self.section(
                        name,
                        branch: "main",
                        refusal: offline.contains(name) ? "\(name) is offline since 22:53" : nil,
                        isHere: name == here
                    )
                },
                order: Self.order
            )
            var machine = ""
            return entries.compactMap { entry in
                if case .header(let title, _, _, _, _) = entry { machine = title }
                guard case .item(let item) = entry, item.isReturnDefault else { return nil }
                return "\(machine) \(item.title)"
            }
        }
        #expect(returnMachine(here: "HardBox", offline: []) == ["HARDBOX Claude"])
        #expect(returnMachine(here: "This Mac", offline: []) == ["THIS MAC Claude"])
        #expect(returnMachine(here: "HardBox", offline: ["HardBox"]) == ["THIS MAC Claude"])
        #expect(returnMachine(here: "This Mac", offline: ["This Mac"]) == ["HARDBOX Claude"])
    }

    @Test("The workspace of the tab in front comes first, then your branch; ↵ opens the main agent in the workspace")
    func workspaceFirst() {
        var opened: [String] = []
        let entries = NewTabMenu.entries(
            [Self.section("IN YOUR BRANCH", branch: "develop", isHere: true) { opened.append("\($0) \($1.name)") }],
            order: [],
            workspace: Self.section("IN WORKSPACE", branch: "names", isHere: true) {
                opened.append("\($0) \($1.name)")
            }
        )
        #expect(Self.headers(entries) == ["IN WORKSPACE names", "IN YOUR BRANCH develop"])
        let items = Self.items(entries)
        #expect(items.map(\.title) == ["Claude", "Shell", "Claude", "Shell"])
        #expect(items.map(\.key) == ["1", "2", "3", "4"])
        #expect(items.map(\.isReturnDefault) == [true, false, false, false])
        items.forEach { $0.action?() }
        #expect(
            opened == ["IN WORKSPACE claude", "IN WORKSPACE shell", "IN YOUR BRANCH claude", "IN YOUR BRANCH shell"]
        )
    }

    @Test("With servers, the workspace of the tab in front stands over every machine")
    func workspaceOverMachines() {
        let entries = NewTabMenu.entries(
            [Self.section("HardBox", branch: "main", isHere: true), Self.section("This Mac", branch: "master")],
            order: Self.order,
            workspace: Self.section("IN WORKSPACE", branch: "names", isHere: true)
        )
        #expect(Self.headers(entries) == ["IN WORKSPACE names", "THIS MAC master", "HARDBOX main"])
        let items = Self.items(entries)
        #expect(items.map(\.key) == ["1", "2", "3", "4", "5", "6"])
        #expect(items.firstIndex(where: \.isReturnDefault) == 0)
    }
}
