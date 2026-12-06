import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The box of a tool or a connection: on, off, or some of a connection's tools on.
private struct AutomationToolBox: View {
    enum Mark {
        case on, off, mixed
    }

    var mark: Mark

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                .fill(mark == .off ? Theme.Color.surfaceTerminal.color : Theme.Color.accent.color)
            RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                .strokeBorder((mark == .off ? Theme.Color.borderControl : Theme.Color.accent).color)
            switch mark {
            case .on:
                SettingsIcon(data: Icon.check.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.checkTick,
                        color: Theme.Color.backdrop.color,
                        lineWidth: FlowsSettingsMetrics.checkTickWidth
                    )
            case .mixed:
                SettingsIcon(data: Icon.minus.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.checkTick,
                        color: Theme.Color.backdrop.color,
                        lineWidth: FlowsSettingsMetrics.checkTickWidth
                    )
            case .off:
                EmptyView()
            }
        }
        .frame(width: FlowsSettingsMetrics.checkbox, height: FlowsSettingsMetrics.checkbox)
    }
}

/// A command of the Commands list, with the × that takes it out.
private struct AutomationCommandChip: View {
    var command: String
    var remove: () -> Void
    @Environment(\.settingsFonts) private var fonts
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: AutomationsMetrics.commandChipGap) {
            Text(command)
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textBody.color)
                .lineLimit(1)
            Button(action: remove) {
                SettingsIcon(data: Icon.close.pathData)
                    .icon(
                        size: AutomationsMetrics.commandRemoveIcon,
                        color: (isHovered ? Theme.Color.textPrimary : Theme.Color.textMuted).color,
                        lineWidth: Icon.close.strokeWidth
                    )
                    .frame(width: AutomationsMetrics.commandRemove, height: AutomationsMetrics.commandRemove)
                    .background(
                        RoundedRectangle(cornerRadius: AutomationsMetrics.commandRemoveRadius)
                            .fill(isHovered ? Theme.Color.surfaceSelected.color : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .onHover { isHovered = $0 }
            .accessibilityLabel("Remove \(command)")
        }
        .padding(.leading, AutomationsMetrics.commandChipLeading)
        .padding(.trailing, AutomationsMetrics.commandChipTrailing)
        .frame(height: AutomationsMetrics.commandChipHeight)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                .strokeBorder(Theme.Color.borderControl.color)
        )
    }
}

/// The Tools tab: everything is off until turned on; the agent's own tools, then `drakkar.start_task`, then the
/// connections' tools.
struct AutomationToolsTab: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var automation: Automation
    @Environment(\.settingsFonts) private var fonts

    private static let startTask = AutomationsStore.startTaskTool
    private var connections: ConnectionsStore { model.app.connections }

    private var groups: [AutomationToolGroup] {
        // In the order of the list in Settings › Connections, where the folders are.
        let listed = connections.snapshot.listed.compactMap { $0.allowed ?? $0.current }
        // An automation of a project takes only what is bound to it; one of no project takes everything.
        let reach = ConnectionReach.project(automation.projectPath)
        var boundElsewhere: [String: String] = [:]
        for connection in listed {
            if let binding = connections.snapshot.boundElsewhere(connection.name, against: reach) {
                boundElsewhere[connection.name] = ConnectionsStore.chip(connections.bindingNames(of: binding))
            }
        }
        return AutomationsPage.toolGroups(
            connections: listed,
            statuses: connections.statuses,
            turnedOn: automation.tools.filter { $0 != Self.startTask },
            folders: connections.snapshot.folderNames,
            boundElsewhere: boundElsewhere,
            missing: model.app.automations.missingConnections(of: entry)
        )
    }

    var body: some View {
        // On the tab, not where `section` is set: that happens in several places, such as an Inbox item's button.
        content.task { connections.listToolsOnce() }
    }

    @ViewBuilder private var content: some View {
        let groups = groups
        if connections.snapshot.entries.isEmpty, groups.isEmpty {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s10) {
                builtInGroup
                drakkarGroup
                noConnectionsGroup
            }
            .padding(AutomationsMetrics.toolsInsets)
        } else {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s10) {
                HStack(alignment: .top, spacing: DesignTokens.Space.s12) {
                    Text("Everything is off until you turn it on. This folder's files are always allowed.")
                        .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SettingsButton(title: "Add connection…") { model.openAddConnection() }
                }
                builtInGroup
                drakkarGroup
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.name) { group($0) }
                }
            }
            .padding(AutomationsMetrics.toolsInsets)
        }
    }

    // MARK: - Built-in

    private struct BuiltInTool {
        var name: String
        var about: String
        var hint: String?

        var title: String { AutomationsPage.builtInTitle(name) ?? name }
    }

    private static let builtInTools = [
        BuiltInTool(name: AutomationToolName.webSearchName, about: "Search the web"),
        BuiltInTool(name: AutomationToolName.webFetchName, about: "Read a page by its address"),
        BuiltInTool(
            name: AutomationToolName.subagentsName,
            about: "Hand parts of the work to helper agents",
            hint: "They get the same tools as this automation."
        ),
    ]

    private var builtInGroup: some View {
        let count = AutomationsPage.builtInCount(in: automation.tools)
        let total = AutomationsPage.builtInRowCount
        let mark: AutomationToolBox.Mark = count == 0 ? .off : count == total ? .on : .mixed
        return VStack(alignment: .leading, spacing: 0) {
            groupRow(name: "Built-in", mark: mark, count: "\(count) of \(total)", failed: false) {
                change { AutomationsPage.togglingBuiltIn(in: $0) }
            }
            commandsRow(AutomationsPage.commands(in: automation.tools))
            ForEach(Self.builtInTools, id: \.name) { tool in
                toolRow(
                    name: tool.name,
                    title: tool.title,
                    about: tool.about,
                    isOn: automation.tools.contains(tool.name),
                    isWord: true
                )
                if let hint = tool.hint { self.hint(hint) }
            }
        }
    }

    /// Commands: its box is on or off, and the words beside it say how much is on.
    @ViewBuilder private func commandsRow(_ commands: AutomationCommands) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s8) {
            Button {
                change { AutomationsPage.togglingCommands(in: $0) }
            } label: {
                HStack(spacing: DesignTokens.Space.s8) {
                    AutomationToolBox(mark: commands == .off ? .off : .on)
                    Text("Commands")
                        .font(fonts.field)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .frame(width: AutomationsMetrics.toolNameWidth, alignment: .leading)
                }
                .frame(height: AutomationsMetrics.toolRowHeight)
                .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .accessibilityLabel("Commands")
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(commands == .off ? "off" : "on")
            switch commands {
            case .off:
                commandsWords("Run commands on this Mac; they write only to data/", color: Theme.Color.textMuted)
            case .any:
                commandsWords("Any command on this Mac", color: Theme.Color.textBody)
            case .only(let list):
                WrappingStack(spacing: DesignTokens.Space.s4, rowSpacing: AutomationsMetrics.commandChipsRowGap) {
                    Text("Only:")
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .padding(.trailing, AutomationsMetrics.commandOnlyGap)
                    ForEach(list, id: \.self) { command in
                        AutomationCommandChip(command: command) {
                            change { AutomationsPage.removing(command: command, from: $0) }
                        }
                    }
                }
                .padding(.vertical, AutomationsMetrics.commandChipsTop)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, AutomationsMetrics.toolIndent)
        switch commands {
        case .off: EmptyView()
        case .any:
            hint("Runs any command; it reads only this automation's folder and the project, and writes only to data/.")
        case .only:
            hint(
                "Read-only commands like ls, cat and grep also run, only inside this automation’s folders and its "
                    + "project."
            )
        }
    }

    private func commandsWords(_ words: String, color: RGBA) -> some View {
        Text(words)
            .font(fonts.small)
            .foregroundStyle(color.color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, minHeight: AutomationsMetrics.toolRowHeight, alignment: .leading)
    }

    // MARK: - Drakkar

    private var drakkarGroup: some View {
        let isOn = automation.tools.contains(Self.startTask)
        return VStack(alignment: .leading, spacing: 0) {
            groupRow(name: "Drakkar", mark: isOn ? .on : .off, count: "\(isOn ? 1 : 0) of 1", failed: false) {
                toggle([Self.startTask])
            }
            toolRow(name: Self.startTask, about: "Start a task in its own workspace", isOn: isOn)
            hint(startTaskHint)
        }
    }

    /// A muted line under a tool's row.
    private func hint(_ text: String) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineSpacing(AutomationsMetrics.hintLineGap)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, AutomationsMetrics.toolHintIndent)
            .padding(.top, DesignTokens.Space.s2)
            .padding(.bottom, DesignTokens.Space.s4)
    }

    private var startTaskHint: String {
        let noProject =
            automation.projectPath == nil ? " No project here, so the agent names one from Drakkar’s list." : ""
        return "Off: the agent only proposes a plan, and you start tasks from the Inbox. On: each task gets its own "
            + "workspace and agent. It stops when done and waits for you, unless the prompt tells it to merge."
            + noProject
            + " This acts on what the agent reads, so do not combine it with reading chats from people you don’t trust."
    }

    // MARK: - Connections

    @ViewBuilder private func group(_ group: AutomationToolGroup) -> some View {
        let names = group.tools.map(\.name)
        let onCount = names.count { automation.tools.contains($0) }
        let mark: AutomationToolBox.Mark = onCount == 0 ? .off : onCount == names.count ? .on : .mixed
        if group.isMissing {
            missingGroup(group, names: names, mark: mark)
        } else if let variable = group.variable {
            groupRow(name: group.name, mark: mark, count: "env", failed: false, blocked: group.blockedWords) {
                toggle(names)
            }
            if onCount > 0, group.onlyFor == nil {
                hint("In the environment as $\(variable): the agent, Run first and Run after can read it.")
            }
        } else {
            serverGroup(group, names: names, onCount: onCount, mark: mark)
        }
    }

    @ViewBuilder private func serverGroup(
        _ group: AutomationToolGroup,
        names: [String],
        onCount: Int,
        mark: AutomationToolBox.Mark
    ) -> some View {
        groupRow(
            name: group.name,
            mark: mark,
            count: "\(onCount) of \(names.count)",
            failed: group.failed,
            blocked: group.blockedWords
        ) {
            toggle(names)
        }
        ForEach(group.tools, id: \.name) { tool in
            toolRow(name: tool.name, about: tool.about, isOn: automation.tools.contains(tool.name))
        }
    }

    /// A connection not in Connections: `missing` on its row, a server's tools still on, then why with Add connection…
    /// filled in with it.
    @ViewBuilder private func missingGroup(
        _ group: AutomationToolGroup,
        names: [String],
        mark: AutomationToolBox.Mark
    ) -> some View {
        let font = fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize)
        groupRow(name: group.name, mark: mark, count: "", failed: false, blocked: group.blockedWords) {
            toggle(names)
        }
        if group.variable == nil {
            ForEach(group.tools, id: \.name) { tool in
                toolRow(name: tool.name, about: tool.about, isOn: automation.tools.contains(tool.name))
            }
        }
        WrappingStack(spacing: DesignTokens.Space.s4, rowSpacing: AutomationsMetrics.hintLineGap) {
            Text("Not in Connections, so this automation doesn’t run. Untick it, or add it again:")
                .font(font)
                .foregroundStyle(Theme.Color.textMuted.color)
            SettingsLink(title: "Add connection…", font: font, hovers: true) {
                model.openAddConnection(
                    AutomationsPage.addDraft(forMissing: group, folders: connections.snapshot.folderNames)
                )
            }
            .fixedSize()
        }
        .padding(.leading, AutomationsMetrics.toolHintIndent)
        .padding(.top, DesignTokens.Space.s2)
        .padding(.bottom, DesignTokens.Space.s4)
    }

    /// Turns all of `names` off when all are on, otherwise on.
    private func toggle(_ names: [String]) {
        let turningOff = names.allSatisfy(automation.tools.contains)
        ui.change(entry.slug) { automation in
            if turningOff {
                automation.tools.removeAll(where: names.contains)
            } else {
                automation.tools += names.filter { !automation.tools.contains($0) }
            }
        }
    }

    /// Changes the tools as they are when the change runs.
    private func change(_ tools: @escaping ([String]) -> [String]) {
        ui.change(entry.slug) { $0.tools = tools($0.tools) }
    }

    private func groupRow(
        name: String,
        mark: AutomationToolBox.Mark,
        count: String,
        failed: Bool,
        blocked: String? = nil,
        toggle: @escaping () -> Void
    ) -> some View {
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s8) {
                AutomationToolBox(mark: mark)
                Text(name).font(fonts.field).foregroundStyle(Theme.Color.textPrimary.color)
                Spacer(minLength: 0)
                if let blocked {
                    Text(blocked)
                        .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                        .foregroundStyle(Theme.Color.statusError.color)
                } else if failed {
                    Text("failed")
                        .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                        .foregroundStyle(Theme.Color.statusError.color)
                } else {
                    Text(count).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
            .frame(height: AutomationsMetrics.groupRowHeight)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel(blocked.map { "\(name), \($0)" } ?? name)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(mark == .on ? "on" : mark == .off ? "off" : "mixed")
    }

    /// The row of the tool named `name`, shown as `title` when it has one: a word in the body font, not a name.
    private func toolRow(
        name: String,
        title: String? = nil,
        about: String,
        isOn: Bool,
        isWord: Bool = false
    ) -> some View {
        Button {
            toggle([name])
        } label: {
            HStack(spacing: DesignTokens.Space.s8) {
                AutomationToolBox(mark: isOn ? .on : .off)
                Text(title ?? name)
                    .font(isWord ? fonts.field : fonts.mono)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: AutomationsMetrics.toolNameWidth, alignment: .leading)
                    .help(title ?? name)
                Text(about)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(about)
                Spacer(minLength: 0)
            }
            .padding(.leading, AutomationsMetrics.toolIndent)
            .frame(height: AutomationsMetrics.toolRowHeight)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel(title ?? name)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
    }

    /// Connections with none yet: a group of the list like the others, its box's place empty as there is nothing to
    /// turn on, and under it what a connection is with the links to add one.
    private var noConnectionsGroup: some View {
        let font = fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.s8) {
                Color.clear.frame(width: FlowsSettingsMetrics.checkbox, height: FlowsSettingsMetrics.checkbox)
                Text("Connections").font(fonts.field).foregroundStyle(Theme.Color.textPrimary.color)
                Spacer(minLength: 0)
                Text("0").font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
            .frame(height: AutomationsMetrics.groupRowHeight)
            .accessibilityElement(children: .combine)
            WrappingStack(spacing: DesignTokens.Space.s4, rowSpacing: AutomationsMetrics.hintLineGap) {
                Text("None yet: a connection is how the agent reaches logs, chats or a server.")
                    .font(font)
                    .foregroundStyle(Theme.Color.textMuted.color)
                HStack(spacing: DesignTokens.Space.s4) {
                    SettingsLink(title: "Add connection…", font: font, hovers: true) { model.openAddConnection() }
                    if let source = connections.importSource {
                        Text("·").font(font).foregroundStyle(Theme.Color.textMuted.color)
                        SettingsLink(title: "Import from \(source)", font: font, hovers: true) {
                            model.openConnectionsImport()
                        }
                    }
                }
                .fixedSize()
            }
            .padding(.leading, AutomationsMetrics.toolHintIndent)
            .padding(.top, DesignTokens.Space.s2)
            .padding(.bottom, DesignTokens.Space.s4)
        }
    }
}
