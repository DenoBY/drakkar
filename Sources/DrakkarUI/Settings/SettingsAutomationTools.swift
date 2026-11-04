import DrakkarCore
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

/// The Tools tab: everything is off until turned on; `drakkar.start_task` over the connections' tools.
struct AutomationToolsTab: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var automation: Automation
    @Environment(\.settingsFonts) private var fonts

    private static let startTask = AutomationsStore.startTaskTool
    private var connections: ConnectionsStore { model.app.connections }

    private var groups: [AutomationToolGroup] {
        AutomationsPage.toolGroups(
            connections: connections.snapshot.entries.compactMap { $0.allowed ?? $0.current },
            statuses: connections.statuses,
            turnedOn: automation.tools.filter { $0 != Self.startTask }
        )
    }

    var body: some View {
        let groups = groups
        if connections.snapshot.entries.isEmpty, groups.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                drakkarGroup.padding(AutomationsMetrics.toolsInsets)
                noConnections
            }
        } else {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s10) {
                HStack(alignment: .top, spacing: DesignTokens.Space.s12) {
                    Text("Everything is off until you turn it on. This folder's files are always allowed.")
                        .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SettingsButton(title: "Add connection…") { model.openAddConnection() }
                }
                warnings
                drakkarGroup
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.name) { group($0) }
                }
            }
            .padding(AutomationsMetrics.toolsInsets)
        }
    }

    // MARK: - Warnings

    @ViewBuilder private var warnings: some View {
        let commands = automation.tools.filter { $0 != Self.startTask && connections.runsCommands(tool: $0) }
        if !commands.isEmpty {
            warning(
                names: commands.joined(separator: ", "),
                words: " \(commands.count == 1 ? "runs" : "run") commands: the agent can run anything this "
                    + "connection allows."
            )
        }
        if automation.tools.contains(Self.startTask) {
            warning(
                names: Self.startTask,
                words: " starts agents on what this automation reads. Do not combine it with reading chats from "
                    + "people you don’t trust."
            )
        }
    }

    private func warning(names: String, words: String) -> some View {
        var text = AttributedString(names)
        text.font = fonts.monoSmall
        text += AttributedString(words)
        return HStack(alignment: .top, spacing: DesignTokens.Space.s8) {
            SettingsIcon(data: Icon.warning.pathData)
                .icon(size: FlowsSettingsMetrics.icon, color: Theme.Color.statusWaiting.color)
                .padding(.top, DesignTokens.Space.s2)
            Text(text)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(AutomationsMetrics.warnInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.promptFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.promptBorder.color))
    }

    // MARK: - Drakkar

    private var drakkarGroup: some View {
        let isOn = automation.tools.contains(Self.startTask)
        return VStack(alignment: .leading, spacing: 0) {
            groupRow(name: "Drakkar", mark: isOn ? .on : .off, count: "\(isOn ? 1 : 0) of 1", failed: false) {
                toggle([Self.startTask])
            }
            toolRow(
                AutomationToolGroup.Tool(name: Self.startTask, about: "Start a task in its own workspace"),
                isOn: isOn
            )
            Text(startTaskHint)
                .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineSpacing(AutomationsMetrics.hintLineGap)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, AutomationsMetrics.toolHintIndent)
                .padding(.top, DesignTokens.Space.s2)
                .padding(.bottom, DesignTokens.Space.s4)
        }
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
        groupRow(name: group.name, mark: mark, count: "\(onCount) of \(names.count)", failed: group.failed) {
            toggle(names)
        }
        ForEach(group.tools, id: \.name) { tool in
            toolRow(tool, isOn: automation.tools.contains(tool.name))
        }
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

    private func groupRow(
        name: String,
        mark: AutomationToolBox.Mark,
        count: String,
        failed: Bool,
        toggle: @escaping () -> Void
    ) -> some View {
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s8) {
                AutomationToolBox(mark: mark)
                Text(name).font(fonts.field).foregroundStyle(Theme.Color.textPrimary.color)
                Spacer(minLength: 0)
                if failed {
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
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(mark == .on ? "on" : mark == .off ? "off" : "mixed")
    }

    private func toolRow(_ tool: AutomationToolGroup.Tool, isOn: Bool) -> some View {
        Button {
            toggle([tool.name])
        } label: {
            HStack(spacing: DesignTokens.Space.s8) {
                AutomationToolBox(mark: isOn ? .on : .off)
                Text(tool.name)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: AutomationsMetrics.toolNameWidth, alignment: .leading)
                    .help(tool.name)
                Text(tool.about)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(tool.about)
                Spacer(minLength: 0)
            }
            .padding(.leading, AutomationsMetrics.toolIndent)
            .frame(height: AutomationsMetrics.toolRowHeight)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel(tool.name)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
    }

    private var noConnections: some View {
        VStack(spacing: DesignTokens.Space.s6) {
            Text("No connections yet")
                .font(fonts.title)
                .foregroundStyle(Theme.Color.textPrimary.color)
            Text(ConnectionsPage.emptyText(importSource: model.app.connections.importSource))
                .font(fonts.body)
                .foregroundStyle(Theme.Color.textMuted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: AutomationsMetrics.exampleWidth)
            HStack(spacing: DesignTokens.Space.s8) {
                AllowButton(title: "Add connection…") { model.openAddConnection() }
                if let source = model.app.connections.importSource {
                    SettingsButton(title: "Import from \(source)") { model.openConnectionsImport() }
                }
            }
            .padding(.top, DesignTokens.Space.s8)
        }
        .padding(DesignTokens.Space.s24)
        .frame(maxWidth: .infinity)
    }
}
