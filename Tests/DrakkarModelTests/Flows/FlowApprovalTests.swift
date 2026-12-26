import DrakkarModel
import Foundation
import Testing

/// An agent that runs each line of a file starting with `$ ` as it loads it.
private struct DollarLoad: FlowLoadCommands {
    var prefix = "$ "

    func loadCommands(in text: String) -> [String] {
        text.components(separatedBy: "\n").filter { $0.hasPrefix(prefix) }
    }

    func runs(of line: FlowLine) -> [String] { loadCommands(in: line.text) }
}

@Suite("Flow approvals")
struct FlowApprovalTests {
    private static let loading = DollarLoad()

    private static func line(
        _ kind: FlowPlace.Kind,
        _ text: String = "x",
        files: [FlowLineFile] = []
    ) -> FlowLine {
        FlowLine(FlowPlace(agent: .claude, kind: kind, name: "gate"), text: text, files: files)
    }

    private static func file(_ path: String, _ text: String, executable: Bool = false) -> FlowLineFile {
        FlowLineFile(path: path, data: Data(text.utf8), executable: executable)
    }

    private static func key(_ line: FlowLine, _ flow: String = "default") -> String? {
        line.approvalText(inFlow: flow, loading: loading)
    }

    @Test("Hooks need approval; a skill or a subagent only when it runs something by itself; a rule never")
    func needsApproval() {
        #expect(Self.key(Self.line(.hook)) != nil)
        #expect(Self.key(Self.line(.rule, "$ ls")) == nil)
        for kind in [FlowPlace.Kind.skill, .subagent] {
            #expect(Self.key(Self.line(kind)) == nil)
            #expect(Self.key(Self.line(kind, "$ ls")) != nil)
        }
        #expect(Self.key(Self.line(.skill, files: [Self.file("a.md", "x")])) == nil)
        #expect(Self.key(Self.line(.skill, files: [Self.file("a", "x", executable: true)])) != nil)
        #expect(
            Self.line(.skill, "$ ls", files: [Self.file("a.sh", "#!/bin/sh")]).runsByItself(loading: Self.loading)
                == ["a.sh (executable)", "$ ls"]
        )
    }

    @Test("The approval covers every file of a hook, its place and flow, not its name, About, switch or group")
    func approvalText() {
        let hook = Self.line(.hook, "{}", files: [Self.file("check.sh", "helper"), Self.file("helper", "a")])
        let base = Self.key(hook)
        var cosmetic = hook
        cosmetic.title = "Renamed"
        cosmetic.about = "Says"
        cosmetic.enabled = false
        cosmetic.group = "review"
        #expect(Self.key(cosmetic) == base)

        var changed = Array(repeating: hook, count: 6)
        changed[0].files[1] = Self.file("helper", "b")
        changed[1].files[0].executable = true
        changed[2].files[0].path = "check"
        changed[3].files.append(Self.file("more", ""))
        changed[4].text = "{ }"
        changed[5].place.name = "other"
        let keys = changed.map { Self.key($0) } + [Self.key(hook, "other")]
        #expect(Set(keys + [base]).count == keys.count + 1)
    }

    @Test("A flow runs what any of the agents would run, each thing once")
    func anyAgent() {
        let any = AnyAgentLoadCommands([DollarLoad(), DollarLoad(prefix: "% "), DollarLoad()])
        #expect(any.runs(of: Self.line(.skill, "$ a\n% b")) == ["$ a", "% b"])
        #expect(any.loadCommands(in: "$ a\n% b") == ["$ a", "% b"])
    }

    @Test("The marks of who wrote a text read back; one Drakkar does not know names nobody")
    func marks() {
        for change in [FlowChange.agent(.claude), .imported, .outside] {
            #expect(FlowChange(mark: change.mark) == change)
        }
        for author in [FlowVersionAuthor.user, .agent(.claude), .outside] {
            #expect(FlowVersionAuthor(mark: author.mark) == author)
        }
        #expect(FlowChange(mark: "someone") == nil && FlowVersionAuthor(mark: "someone") == nil)
    }

    @Test("A change keeps only what differs, and makes the line again over what it is by then")
    func edit() {
        let old = Self.line(.hook, "{}", files: [Self.file("a", "1"), Self.file("b", "1")])
        var new = old
        new.group = "review"
        new.files = [Self.file("a", "2")]
        let edit = FlowLineEdit(from: old, to: new)
        #expect(edit.files.map(\.path) == ["a"] && edit.removed == ["b"] && edit.text == nil && edit.title == nil)
        #expect(edit.applied(to: old) == new)
        var meanwhile = old
        meanwhile.title = "Renamed"
        #expect(edit.applied(to: meanwhile).title == "Renamed")
        new.group = nil
        #expect(FlowLineEdit(from: edit.applied(to: old), to: new).applied(to: edit.applied(to: old)).group == nil)
    }
}
