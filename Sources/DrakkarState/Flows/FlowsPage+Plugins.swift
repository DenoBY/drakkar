import DrakkarCore
import DrakkarServices
import Foundation

/// Whether a plugin line of a flow loads, and why not.
package enum FlowPluginStatus: Sendable, Hashable {
    /// Linked into the projects that follow the flow (when the line is on).
    case loads(ImportedFlowPlugin)
    /// Its newest copy runs something the user has not allowed; projects keep the copy allowed
    /// before, if there is one.
    case waitingForAllow(ImportedFlowPlugin)
    /// Another plugin of the flow, or the flow's own, has this name; the agent would load only one.
    case clash(name: String)
    /// Imported on this Mac, but its copy can't be read: gone, or its manifest broken.
    case notLoaded(UnreadableFlowPlugin)
    /// This Mac has no record of it, such as a flows folder copied from another one.
    case missing

    /// The imported plugin, when there is one.
    package var plugin: ImportedFlowPlugin? {
        switch self {
        case .loads(let plugin), .waitingForAllow(let plugin): plugin
        case .clash, .notLoaded, .missing: nil
        }
    }

    /// Where it came from, when this Mac knows.
    package var source: FlowPluginSource? {
        if case .notLoaded(let unreadable) = self { return unreadable.source }
        return plugin?.source
    }
}

/// An import waiting for the user's answer: a plugin that runs something, shown with what it runs.
package struct FlowPluginQuestion: Sendable, Hashable, Identifiable {
    /// The flow it is for.
    package var flow: String
    /// A plugin just copied in, not in the flow yet; `nil` for an Allow of an imported one.
    package var stage: FlowPluginStage?
    /// An imported plugin waiting for Allow.
    package var plugin: ImportedFlowPlugin?

    package var id: String { stage?.id ?? plugin?.slug ?? flow }

    package init(flow: String, stage: FlowPluginStage? = nil, plugin: ImportedFlowPlugin? = nil) {
        self.flow = flow
        self.stage = stage
        self.plugin = plugin
    }

    /// What it holds.
    package var contents: FlowPluginContents? { stage?.contents ?? plugin?.contents }

    /// The question's title: `Allow team-conventions to run on this Mac?`.
    package var title: String {
        "Allow \(contents?.name ?? "the plugin") to run on this Mac?"
    }

    /// What runs, a line each: `Hook PostToolUse (Edit|Write): ./bin/format`, `bin/format`.
    package var runs: String {
        contents?.runsText ?? ""
    }

    /// What allowing it means, under ``runs``.
    package func note(dialect: any FlowDialect) -> String {
        "\(dialect.product) runs these in every project with this flow. "
            + "Drakkar asks again when an update changes them."
    }
}

extension FlowsPage {
    /// The status of every plugin line of `flow`, by line id.
    ///
    /// Enabled lines are taken in order: the first plugin with a name wins, a later one with the same
    /// name (or `ownPlugin`, the flow's own) clashes. A disabled line never clashes, nor does one whose
    /// copy can't be read: the agent loads nothing of it.
    package static func pluginStatuses(
        of flow: Flow,
        imported: [ImportedFlowPlugin],
        unreadable: [UnreadableFlowPlugin] = [],
        ownPlugin: String
    ) -> [String: FlowPluginStatus] {
        let bySlug = Dictionary(imported.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        let unreadableBySlug = Dictionary(unreadable.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        var taken: Set<String> = [ownPlugin]
        var statuses: [String: FlowPluginStatus] = [:]
        for line in flow.lines {
            guard case .plugin(let slug) = line.kind else { continue }
            guard let plugin = bySlug[slug] else {
                statuses[line.id] = unreadableBySlug[slug].map(FlowPluginStatus.notLoaded) ?? .missing
                continue
            }
            let names = [plugin.slug, plugin.contents.name.lowercased()]
            if line.enabled {
                guard names.allSatisfy({ !taken.contains($0) }) else {
                    statuses[line.id] = .clash(name: plugin.contents.name)
                    continue
                }
                taken.formUnion(names)
            }
            statuses[line.id] = plugin.isAllowed ? .loads(plugin) : .waitingForAllow(plugin)
        }
        return statuses
    }

    /// The imported plugins `flow` links into its projects: enabled lines without a clash, each to
    /// the copy the user allowed; an Update waiting for Allow keeps the copy before it.
    package static func pluginLinks(of flow: Flow, imported: [ImportedFlowPlugin], ownPlugin: String)
        -> [FlowPluginLink]
    {
        let statuses = pluginStatuses(of: flow, imported: imported, ownPlugin: ownPlugin)
        return flow.lines.compactMap { line in
            guard line.enabled, let plugin = statuses[line.id]?.plugin, let folder = plugin.loadedFolder else {
                return nil
            }
            return FlowPluginLink(name: plugin.slug, folder: folder)
        }
    }

    /// The note right of a plugin line: what it holds, or why it does not load.
    package static func pluginDetail(_ status: FlowPluginStatus, dialect: any FlowDialect) -> String {
        switch status {
        case .loads(let plugin): plugin.contents.detail(agent: dialect.agent)
        case .waitingForAllow: "updated · waiting for Allow"
        case .clash(let name): "not loaded: another plugin is named \(name)"
        case .notLoaded(let unreadable):
            switch unreadable.problem {
            case .copyMissing: "not loaded: its copy is missing"
            case .manifest: "not loaded: \(dialect.pluginManifest.split(separator: "/").last ?? "") can’t be read"
            }
        case .missing: "not imported on this Mac"
        }
    }

    /// The full error behind a line whose copy can't be read, for the tooltip of its note; `nil`
    /// for any other line.
    package static func pluginProblem(_ status: FlowPluginStatus, dialect: any FlowDialect) -> String? {
        guard case .notLoaded(let unreadable) = status else { return nil }
        return unreadable.message(dialect: dialect)
    }

    /// What a plugin block holds, in the words of a set's summary: `4 skills · 1 role · 1 hook`,
    /// then the servers and programs it starts; or why it does not load.
    package static func pluginSummary(_ status: FlowPluginStatus, dialect: any FlowDialect) -> String {
        guard let plugin = status.plugin else { return pluginDetail(status, dialect: dialect) }
        let contents = plugin.contents
        var parts: [String] = []
        let counted = summary(
            counting: contents.skills.map { _ in "skill" } + contents.agents.map { _ in "role" }
                + contents.hooks.map { _ in "hook" }
        )
        if counted != "empty" { parts.append(counted) }
        if contents.servers.contains(where: { $0.kind == .mcp }) { parts.append("MCP") }
        if contents.servers.contains(where: { $0.kind == .lsp }) { parts.append("LSP") }
        if !contents.programs.isEmpty { parts.append("bin") }
        return parts.isEmpty ? "nothing the agent loads" : parts.joined(separator: " · ")
    }

    /// Returns the words of the agent of `dialect` the search of Settings finds the flow list by: its Export
    /// and its home folder.
    package static func listSearchWords(dialect: any FlowDialect) -> [String] {
        ["Export as \(dialect.pluginKind)", dialect.homeFolder]
    }

    /// Returns the words of the agent of `dialect` the search of Settings finds the lines by.
    ///
    /// They are the editor's button and the group titles of the page before the tree, so a search people
    /// learned still finds it.
    package static func lineSearchWords(dialect: any FlowDialect) -> [String] {
        let agent = dialect.agent.name
        return [
            FlowEditor.buttonTitle(agent: dialect.agent), "ask \(agent)", "When \(agent) sees it fits",
            "\(agent) hands work to", "When \(agent) uses a tool", "Before \(agent) says done",
        ]
    }

    /// The tag after a plugin block's name: `plugin · git`, `plugin · folder`, or `plugin` when this
    /// Mac has no record of it.
    package static func pluginTag(_ status: FlowPluginStatus?) -> String {
        switch status?.source {
        case .git: "plugin · git"
        case .folder: "plugin · folder"
        case nil: "plugin"
        }
    }

    /// A failed import, update, Allow or export in words.
    package static func importProblem(_ error: any Error, action: String, dialect: any FlowDialect) -> String {
        if let error = error as? FlowPluginError { return error.message(dialect: dialect) }
        return FlowsPage.problem(error, action: action, line: "", flowsFolder: nil).text
    }

    /// The line `stage` becomes in `flow`.
    ///
    /// - Throws: `FlowPluginError.nameClash` when another plugin of the flow has its name.
    package static func pluginLine(
        for stage: FlowPluginStage,
        in flow: Flow,
        imported: [ImportedFlowPlugin],
        reserved: [String]
    ) throws(FlowPluginError) -> FlowLine? {
        let bySlug = Dictionary(imported.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        for line in flow.lines {
            guard case .plugin(let slug) = line.kind else { continue }
            if slug == stage.slug { return nil }
            let name = bySlug[slug]?.contents.name.lowercased() ?? slug
            if name == stage.contents.name.lowercased() { throw .nameClash(stage.contents.name) }
        }
        let id = FlowSlug.make(
            from: stage.slug,
            taken: Set(flow.lines.map(\.id)),
            fallback: "plugin",
            reserved: reserved
        )
        return FlowLine(id: id, title: stage.contents.name, kind: .plugin(name: stage.slug))
    }

    /// The lines `items` of the agent's home folder become in `flow`, with ids not yet taken there.
    package static func lines(from items: [AgentHomeItem], in flow: Flow, reserved: [String]) -> [FlowLine] {
        var taken = Set(flow.lines.map(\.id))
        return items.map { item in
            let id = FlowSlug.make(from: item.line.id, taken: taken, fallback: "line", reserved: reserved)
            taken.insert(id)
            return renamed(item.line, to: id)
        }
    }
}
