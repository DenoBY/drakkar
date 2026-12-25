import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What is picked in the tree of Settings › Flows; the right of the page shows it.
package enum FlowSelection: Sendable, Hashable {
    case set(String)
    /// A line by id.
    case line(String)
    /// A file of a line's folder, the one with its text among them.
    case file(line: String, path: String)

    /// The id of its row in the tree, unique in the flow.
    package var key: String {
        switch self {
        case .set(let id): "set/" + id
        case .line(let id): "line/" + id
        case .file(let line, let path): "file/\(line)/\(path)"
        }
    }

    /// The line it is or whose file it is; `nil` for a set.
    package var line: String? {
        switch self {
        case .line(let id), .file(let id, _): id
        case .set: nil
        }
    }

    /// The same pick with line `old` named `new`, as a new line gets its id on its first save.
    func renaming(line old: String, to new: String) -> FlowSelection {
        switch self {
        case .line(old): .line(new)
        case .file(old, let path): .file(line: new, path: path)
        default: self
        }
    }
}

/// The checkbox of a row of the tree.
package enum FlowTreeCheck: Sendable, Hashable {
    case on
    case off
    /// On, but its set is off, so it does nothing: a grey tick that comes back with it.
    case held
    /// Waiting for Allow: it can't be turned on or off until then.
    case waiting
}

/// A row of the tree of Settings › Flows with the rows under it.
package struct FlowTreeNode: Sendable, Hashable, Identifiable {
    package enum Item: Sendable, Hashable {
        case set(FlowGroup)
        case line(FlowLine)
        /// A file of a line's folder: the line and the file's path in it.
        case file(FlowLine, path: String)
        /// A folder in a line's folder: the line and the folder's path in it. It has no screen of its own.
        case folder(FlowLine, path: String)
    }

    package var item: Item
    /// What a click on the row shows; `nil` for a folder, which a click only collapses.
    package var selection: FlowSelection?
    package var name: String
    /// Under the name: when it acts in plain words, `waits for Allow`, `change waits for Allow`; empty for none.
    package var when: String
    /// True when ``when`` says it waits for Allow.
    package var isWaiting = false
    /// Greyed: it does nothing, being off itself or in a set that is off.
    package var isOff = false
    /// `nil` for a row without a checkbox: a file.
    package var check: FlowTreeCheck?
    /// True for a file of a line's folder that runs as a command.
    package var isExecutable = false
    package var children: [FlowTreeNode] = []

    package var id: String {
        if case .folder(let line, let path) = item { return Self.folderID(line: line.id, path: path) }
        return selection?.key ?? ""
    }

    /// The ``id`` of the row of the folder `path` of `line`.
    static func folderID(line: String, path: String) -> String {
        "folder/\(line)/\(path)"
    }

    /// True for a folder in a line's folder.
    package var isFolder: Bool {
        if case .folder = item { return true }
        return false
    }

    /// Whether the row with ``FlowSelection/key`` `key` is under it, at any depth.
    package func holds(_ key: String) -> Bool {
        children.contains { $0.id == key || $0.holds(key) }
    }

    /// Depth first, itself before its rows.
    package var flattened: [FlowTreeNode] {
        [self] + children.flatMap(\.flattened)
    }
}

extension FlowsPage {
    /// The tree of `flow`, top to bottom: sets with their lines, then the lines in no set.
    ///
    /// Lines go by kind — rules, skills, subagents, hooks — and keep the flow's order within a kind. A line's folder
    /// holds the file with its text, then its folders, then its other files, each by the last part of its path. A line
    /// naming a set the flow lacks is at the top level, greyed.
    ///
    /// - Parameters:
    ///   - flow: The flow, a new line or set not saved yet included.
    ///   - waiting: Ids of the lines waiting for Allow.
    ///   - requests: The agents' changes of its lines that wait for Allow, by line id; those lines work as they are.
    /// - Returns: The top-level rows.
    package static func tree(
        of flow: Flow,
        waiting: Set<String> = [],
        requests: [String: FlowRequest] = [:]
    ) -> [FlowTreeNode] {
        func rows(in group: String?) -> [FlowTreeNode] {
            let lines = flow.lines.filter { line in line.group.flatMap(flow.group(_:))?.id == group }
            return byKind(lines).map { lineNode($0, in: flow, waiting: waiting, requests: requests) }
        }
        let sets = flow.groups.map { group in
            FlowTreeNode(
                item: .set(group),
                selection: .set(group.id),
                name: group.name,
                when: "",
                isOff: !group.enabled,
                check: group.enabled ? .on : .off,
                children: rows(in: group.id)
            )
        }
        return sets + rows(in: nil)
    }

    /// `lines` in tree order: by kind, in their own order within a kind.
    private static func byKind(_ lines: [FlowLine]) -> [FlowLine] {
        FlowPlace.Kind.allCases.flatMap { kind in lines.filter { $0.kind == kind } }
    }

    private static func lineNode(
        _ line: FlowLine,
        in flow: Flow,
        waiting: Set<String>,
        requests: [String: FlowRequest]
    ) -> FlowTreeNode {
        let isWaiting = waiting.contains(line.id)
        let asked = requests[line.id].map { request in
            request.change.kind == .delete ? "removal waits for Allow" : "change waits for Allow"
        }
        let isActive = flow.isActive(line)
        var children: [FlowTreeNode] = []
        if line.isFolder {
            let commands = Set(line.files.filter(\.executable).map(\.path))
            let main = line.place.mainFileName
            children = FolderTreeNode.tree(of: [main] + line.files.map(\.path), main: main)
                .map { fileNode($0, of: line, commands: commands, isOff: !isActive) }
        }
        return FlowTreeNode(
            item: .line(line),
            selection: .line(line.id),
            name: line.title.isEmpty ? "Untitled" : line.title,
            when: isWaiting ? "waits for Allow" : asked ?? when(of: line),
            isWaiting: isWaiting || asked != nil,
            isOff: !isActive,
            check: isWaiting ? .waiting : !line.enabled ? .off : isActive ? .on : .held,
            children: children
        )
    }

    /// The row of a file or folder of `line`, with what the folder holds.
    private static func fileNode(
        _ node: FolderTreeNode,
        of line: FlowLine,
        commands: Set<String>,
        isOff: Bool
    ) -> FlowTreeNode {
        FlowTreeNode(
            item: node.isFolder ? .folder(line, path: node.path) : .file(line, path: node.path),
            selection: node.isFolder ? nil : .file(line: line.id, path: node.path),
            name: node.name,
            when: "",
            isOff: isOff,
            isExecutable: commands.contains(node.path),
            children: node.children.map { fileNode($0, of: line, commands: commands, isOff: isOff) }
        )
    }

    /// When `line` acts, under its name in the tree: in plain words, or for a hook its first event and matcher.
    package static func when(of line: FlowLine) -> String {
        switch line.kind {
        case .rule: return "always"
        case .skill: return "the agent loads it"
        case .subagent: return "the agent hands work to it"
        case .hook:
            let events = hookEvents(of: line)
            return (events.first ?? "no events yet") + (events.count > 1 ? " +\(events.count - 1)" : "")
        }
    }
}
