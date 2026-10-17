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
    /// Another plugin of the flow, or the flow's own, has this name; claude would load only one.
    case clash(name: String)
    /// Imported on this Mac, but its copy can't be read: gone, or its `plugin.json` broken.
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
    package var note: String {
        "Claude Code runs these in every project with this flow. "
            + "Drakkar asks again when an update changes them."
    }
}

/// A skill, agent or hook of an imported plugin, shown read-only in its block.
package struct FlowPluginRow: Sendable, Hashable {
    package var title: String
    /// Its description; empty for a hook, whose event is in its title.
    package var detail: String
}

/// A group of an imported plugin's block.
package struct FlowPluginSection: Sendable, Hashable, Identifiable {
    package var group: FlowGroup
    package var rows: [FlowPluginRow]

    package var id: FlowGroup { group }
}

extension FlowsPage {
    /// The status of every plugin line of `flow`, by line id.
    ///
    /// Enabled lines are taken in order: the first plugin with a name wins, a later one with the same
    /// name (or `drakkar`, the flow's own) clashes. A disabled line never clashes, nor does one whose
    /// copy can't be read: claude loads nothing of it.
    package static func pluginStatuses(
        of flow: Flow,
        imported: [ImportedFlowPlugin],
        unreadable: [UnreadableFlowPlugin] = []
    ) -> [String: FlowPluginStatus] {
        let bySlug = Dictionary(imported.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        let unreadableBySlug = Dictionary(unreadable.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        var taken: Set<String> = [FlowPluginWriter.pluginName]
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
    package static func pluginLinks(of flow: Flow, imported: [ImportedFlowPlugin]) -> [FlowPluginLink] {
        let statuses = pluginStatuses(of: flow, imported: imported)
        return flow.lines.compactMap { line in
            guard line.enabled, let plugin = statuses[line.id]?.plugin, let folder = plugin.loadedFolder else {
                return nil
            }
            return FlowPluginLink(name: plugin.slug, folder: folder)
        }
    }

    /// The note right of a plugin line: what it holds, or why it does not load.
    package static func pluginDetail(_ status: FlowPluginStatus) -> String {
        switch status {
        case .loads(let plugin): plugin.contents.detail
        case .waitingForAllow: "updated · waiting for Allow"
        case .clash(let name): "not loaded: another plugin is named \(name)"
        case .notLoaded(let unreadable):
            switch unreadable.problem {
            case .copyMissing: "not loaded: its copy is missing"
            case .manifest: "not loaded: plugin.json can’t be read"
            }
        case .missing: "not imported on this Mac"
        }
    }

    /// The full error behind a line whose copy can't be read, for the tooltip of its note; `nil`
    /// for any other line.
    package static func pluginProblem(_ status: FlowPluginStatus) -> String? {
        guard case .notLoaded(let unreadable) = status else { return nil }
        return unreadable.message
    }

    /// What a plugin block holds, in the words of a set's summary: `4 skills · 1 role · 1 hook`,
    /// then the servers and programs it starts; or why it does not load.
    package static func pluginSummary(_ status: FlowPluginStatus) -> String {
        guard let plugin = status.plugin else { return pluginDetail(status) }
        let contents = plugin.contents
        var parts: [String] = []
        let counted = summary(
            counting: contents.skills.map { _ in "skill" } + contents.agents.map { _ in "role" }
                + contents.hooks.map { _ in "hook" }
        )
        if counted != "empty" { parts.append(counted) }
        if contents.servers.contains(where: { $0.kind == .mcp }) { parts.append("MCP") }
        if contents.servers.contains(where: { $0.kind == .lsp }) { parts.append("LSP") }
        if !contents.binFiles.isEmpty { parts.append("bin") }
        return parts.isEmpty ? "nothing claude loads" : parts.joined(separator: " · ")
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

    /// What an imported plugin holds, by group, as the read-only rows of its block: skills under
    /// When claude sees it fits, agents under Claude hands work to, hooks under Other hooks.
    package static func pluginSections(_ contents: FlowPluginContents) -> [FlowPluginSection] {
        let skills = contents.skills.map { FlowPluginRow(title: $0.name, detail: $0.description) }
        let agents = contents.agents.map { FlowPluginRow(title: $0.name, detail: $0.description) }
        let hooks = contents.hooks.map { hook in
            FlowPluginRow(title: hook.matcher.isEmpty ? hook.event : "\(hook.event) · \(hook.matcher)", detail: "")
        }
        return [(FlowGroup.whenFits, skills), (.handsWorkTo, agents), (.otherHooks, hooks)].compactMap { group, rows in
            rows.isEmpty ? nil : FlowPluginSection(group: group, rows: rows)
        }
    }

    /// A failed import, update, Allow or export in words.
    package static func importProblem(_ error: any Error, action: String) -> String {
        if let error = error as? FlowPluginError { return error.message }
        return FlowsPage.problem(error, action: action, line: "", flowsFolder: nil).text
    }

    /// The line `stage` becomes in `flow`.
    ///
    /// - Throws: `FlowPluginError.nameClash` when another plugin of the flow has its name.
    package static func pluginLine(
        for stage: FlowPluginStage,
        in flow: Flow,
        imported: [ImportedFlowPlugin]
    ) throws(FlowPluginError) -> FlowLine? {
        let bySlug = Dictionary(imported.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        for line in flow.lines {
            guard case .plugin(let slug) = line.kind else { continue }
            if slug == stage.slug { return nil }
            let name = bySlug[slug]?.contents.name.lowercased() ?? slug
            if name == stage.contents.name.lowercased() { throw .nameClash(stage.contents.name) }
        }
        let id = FlowSlug.make(from: stage.slug, taken: Set(flow.lines.map(\.id)), fallback: "plugin")
        return FlowLine(id: id, title: stage.contents.name, kind: .plugin(name: stage.slug))
    }

    /// The lines `items` of `~/.claude` become in `flow`, with ids not yet taken there.
    package static func lines(from items: [ClaudeHomeItem], in flow: Flow) -> [FlowLine] {
        var taken = Set(flow.lines.map(\.id))
        return items.map { item in
            let id = FlowSlug.make(from: item.line.id, taken: taken, fallback: "line")
            taken.insert(id)
            return renamed(item.line, to: id)
        }
    }
}
