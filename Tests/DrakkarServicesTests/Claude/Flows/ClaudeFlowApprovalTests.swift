import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

/// What Claude Code's skills and hooks run, and so what flow lines wait for Allow, with the keys their approvals are
/// kept under in `flow-approvals.json`.
@Suite("Claude flow approvals")
struct ClaudeFlowApprovalTests {
    private static let dialect = ClaudeFlowDialect()

    private static let template = FlowLineFile(path: "template.md", data: Data("a".utf8), digest: "aa")
    private static let script = FlowLineFile(
        path: "scripts/collect.sh",
        data: Data("b".utf8),
        digest: "bb",
        executable: true
    )

    private static func skill(_ body: String, _ files: [FlowLineFile] = []) -> FlowLine {
        FlowLine(
            FlowPlace(kind: .skill, name: "notes"),
            text: "---\nname: notes\ndescription: w\n---\n\n\(body)\n",
            files: files
        )
    }

    private static func hook(_ text: String, _ files: [FlowLineFile] = []) -> FlowLine {
        FlowLine(FlowPlace(agent: .claude, kind: .hook, name: "gate"), text: text, files: files)
    }

    private static func key(_ line: FlowLine, loading: any FlowLoadCommands = dialect) -> String? {
        FlowApprovals.key(for: line, inFlow: "default", loading: loading)
    }

    @Test("A skill that runs !`cmd` or holds an executable file needs Allow; any change to its folder asks again")
    func skillFolders() {
        let template = Self.template
        let script = Self.script
        #expect(!Self.skill("Plain text.", [template]).needsApproval(loading: Self.dialect))
        #expect(Self.skill("Status: !`git status`").needsApproval(loading: Self.dialect))
        #expect(Self.skill("Run it.", [script, template]).needsApproval(loading: Self.dialect))
        #expect(!FlowLine(FlowPlace(kind: .rule, name: "r"), text: "!`ls`").needsApproval(loading: Self.dialect))

        let base = Self.key(Self.skill("Run it.", [script, template]))
        #expect(Self.key(Self.skill("Run it now.", [script, template])) != base)
        for files in Self.changed {
            #expect(Self.key(Self.skill("Run it.", files)) != base)
        }
        var notExecutable = script
        notExecutable.executable = false
        #expect(Self.key(Self.skill("Run it.", [notExecutable, template])) == nil)
    }

    /// The files of ``script`` and ``template`` with one of them changed, added or gone.
    private static var changed: [[FlowLineFile]] {
        var changedTemplate = template
        changedTemplate.digest = "ab"
        var renamed = template
        renamed.path = "other.md"
        let extra = FlowLineFile(path: "more.md", data: Data(), digest: "cc")
        return [[script, changedTemplate], [script, renamed], [script, template, extra], [script]]
    }

    @Test("A hook always needs Allow, and any file of its folder, its execute bit or its place changes the key")
    func hookFolders() {
        let text = #"{"hooks": {}}"#
        let hook = Self.hook(text, [Self.script, Self.template])
        let base = Self.key(hook)
        #expect(base != nil && Self.hook(text).needsApproval(loading: Self.dialect))
        for files in Self.changed { #expect(Self.key(Self.hook(text, files)) != base) }
        var notExecutable = Self.script
        notExecutable.executable = false
        #expect(Self.key(Self.hook(text, [notExecutable, Self.template])) != base)
        #expect(Self.key(Self.hook(text + "\n", [Self.script, Self.template])) != base)
        var moved = hook
        moved.place.name = "other"
        #expect(Self.key(moved) != base)
        #expect(FlowApprovals.key(for: hook, inFlow: "work", loading: Self.dialect) != base)

        var said = hook
        said.title = "Gate"
        said.about = "Holds"
        said.group = "review"
        said.enabled = false
        #expect(Self.key(said) == base)
    }

    @Test("Approvals kept on disk still match: the keys of representative lines are the ones stored before")
    func storedKeys() {
        let files = [Self.script, Self.template]
        let keys: [(FlowLine, String)] = [
            (Self.skill("Status: !`git status`"), "6d6962d4434185e563aa65433e630138a5d490ddd598cae5f18796ccb90b7477"),
            (Self.skill("Run it.", files), "025a7ab7d849053233f85d9316ffe77f82bc9dddbdf733d654dd9e5b7e9aa322"),
            (Self.hook(#"{"hooks": {}}"#, files), "e27eadcb4a6aec5c309f5de8eeea72a5e1e13ec0e1fc85c41cc9644e8001833f"),
        ]
        for (line, stored) in keys {
            #expect(Self.key(line) == stored, "\(line.text)")
            // The adapters' reading, which the stores use, gives the same key.
            #expect(Self.key(line, loading: AgentDefinitions.known.flowLoadCommands) == stored, "\(line.text)")
        }
        for plain in ["Plain text.", "A `code` span and ! alone.", "``` not a !block"] {
            #expect(Self.key(Self.skill(plain)) == nil, "\(plain.debugDescription)")
        }
    }

    @Test("Load commands: every ```! block whole, then every !`cmd`; whatever runs is always listed")
    func loadCommands() {
        let body = "Log: !`git log -5`, then !`git status`.\n\n```!\nls -la\npwd\n```\nDone."
        #expect(Self.dialect.loadCommands(in: body) == ["```!\nls -la\npwd\n```", "!`git log -5`", "!`git status`"])
        #expect(Self.dialect.loadCommands(in: "Twice !`ls` and !`ls`") == ["!`ls`", "!`ls`"])
        #expect(Self.dialect.loadCommands(in: "Unclosed\n```!\nls") == ["```!\nls"])
        // A bare or blank `!`` still runs as Claude Code loads it, so it is listed as found.
        #expect(Self.dialect.loadCommands(in: "Odd !`") == ["!``"])
        #expect(Self.dialect.loadCommands(in: "Blank !`  `") == ["!`  `"])
        #expect(Self.dialect.loadCommands(in: "Plain text with `code` and ! marks.").isEmpty)
        #expect(Self.dialect.loadCommands(in: "``` not a !block").isEmpty)
        #expect(AgentDefinitions.known.flowLoadCommands.loadCommands(in: body) == Self.dialect.loadCommands(in: body))
    }

    @Test("A waiting skill shows its executable files, then what it runs as it loads")
    func runsByItself() {
        let line = Self.skill("Run !`git log --oneline -20` first.", [Self.script, Self.template])
        #expect(
            line.runsByItself(loading: Self.dialect)
                == ["scripts/collect.sh (executable)", "!`git log --oneline -20`"]
        )
        #expect(Self.skill("Odd !`").runsByItself(loading: Self.dialect) == ["!``"])
    }
}
