import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

extension FlowsPage {
    // MARK: - Allow

    /// The head of the yellow box of a line waiting for Allow, before what it runs.
    package static func allowHead(_ reason: FlowWaitReason) -> String {
        let then = "It runs only after you allow it:"
        return switch reason {
        case .added: "The agent changed this line. \(then)"
        case .runs: "This line runs something. \(then)"
        case .imported: "This line came with an import and runs something. \(then)"
        case .outside: "This line changed outside Drakkar. \(then)"
        }
    }

    /// Everything a waiting line runs, whole, in Added: what Allow approves.
    ///
    /// Every file of a hook, so a script it calls and a path that leads out of its folder are seen; what a skill or a
    /// subagent runs by itself; the text of a line that runs nothing.
    package static func allowRows(of line: FlowLine, loading: any FlowLoadCommands) -> [AllowRow] {
        if line.kind == .hook { return documents(of: line).map { AllowRow("\($0.name)\n\($0.text)", in: .added) } }
        let runs = line.runsByItself(loading: loading)
        return [AllowRow(runs.isEmpty ? line.text : "Runs: " + runs.joined(separator: " · "), in: .added)]
    }

    /// Everything `request` changes in `line`, by the lines of its files: those that come in Added, those that go in
    /// Removed; a new line as it waits, and none for a removal.
    package static func requestRows(_ request: FlowRequest, over line: FlowLine, loading: any FlowLoadCommands)
        -> [AllowRow]
    {
        if request.change.isAddition { return allowRows(of: line, loading: loading) }
        guard let proposed = request.change.proposed(over: line) else { return [] }
        let old = Dictionary(uniqueKeysWithValues: said(of: line) + documents(of: line).map { ($0.name, $0.text) })
        let new = Dictionary(
            uniqueKeysWithValues: said(of: proposed) + documents(of: proposed).map { ($0.name, $0.text) }
        )
        var rows: [AllowRow] = []
        for name in Set(old.keys).union(new.keys).sorted() where old[name] != new[name] {
            let lines = { (text: String?) in text?.components(separatedBy: "\n") ?? [] }
            let (added, removed) = LineDiff.changes(from: lines(old[name]), to: lines(new[name]))
            for (texts, group) in [(added, AllowRow.Group.added), (removed, .removed)] where !texts.isEmpty {
                let head = name == saidName ? [] : [name]
                rows.append(AllowRow((head + texts).joined(separator: "\n"), in: group))
            }
        }
        return rows
    }

    /// Sorts before every file: the name of what `flow.json` says of a line.
    private static let saidName = ""

    /// What `flow.json` says of `line`, a line each.
    private static func said(of line: FlowLine) -> [(String, String)] {
        let said = [
            "name: \(line.title)", line.about.isEmpty ? nil : "about: \(line.about)",
            line.group.map { "group: \($0)" }, "enabled: \(line.enabled)",
        ]
        return [(saidName, said.compactMap(\.self).joined(separator: "\n"))]
    }

    /// The files of `line` as text, in the order of its tabs; one that is no text by its size and digest.
    private static func documents(of line: FlowLine) -> [(name: String, text: String)] {
        files(of: line).map { path in
            guard let file = line.file(path) else { return (path, line.text) }
            let name = file.path + (file.executable ? " (executable)" : "")
            return (name, editorText(of: file) ?? "\(file.data.count) bytes, not text: \(file.digest)")
        }
    }

    // MARK: - History

    /// The note right of each History entry, newest first: `by you`, `by the agent`, `changed outside`;
    /// `created` for the first version when none was dropped; `nil` for a version kept before Drakkar
    /// noted who wrote it.
    package static func historyNotes(_ authors: [FlowVersionAuthor?]) -> [String?] {
        authors.enumerated().map { index, author in
            if index == authors.count - 1, authors.count < FileFlowStore.historyLimit { return "created" }
            switch author {
            case .user: return "by you"
            case .agent: return "by the agent"
            case .outside: return "changed outside"
            case nil: return nil
            }
        }
    }

    // MARK: - Lines

    /// A copy of `line` for Duplicate: `<title> copy`, with a file name not taken in `flow`, in the
    /// same group.
    package static func duplicate(_ line: FlowLine, in flow: Flow, reserved: [String]) -> FlowLine {
        var named = line
        named.title = (line.title.isEmpty ? line.place.name : line.title) + " copy"
        var copy = Self.named(named, in: flow, reserved: reserved)
        copy.title = line.title.isEmpty ? "" : named.title
        copy.lost = line.lost
        return copy
    }

    /// Why `data` can't be shown as text; `nil` for UTF-8 text.
    nonisolated package static func unreadable(_ data: Data) -> UnreadableText? {
        if data.contains(0) { return .binary }
        return String(data: data, encoding: .utf8) == nil ? .notUTF8 : nil
    }
}
