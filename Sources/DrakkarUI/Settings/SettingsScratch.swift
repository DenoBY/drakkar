import AppKit
import DrakkarCore
import DrakkarModel
import SwiftUI

/// Sizes of Settings › Scratch: the warning sign on the first line of the hint.
private enum ScratchSettingsMetrics {
    static let warningIcon: CGFloat = 12
    static let warningTop: CGFloat = DesignTokens.Space.s3
}

enum ScratchSettingsText {
    static func lead(_ agents: [AgentKind]) -> String {
        "\(only(agents).map { "A \($0.displayName)" } ?? "An agent") you can ask from anywhere, away from your projects. "
            + "It can change your automations, connections, flows and any project's backlog, but no workspaces. The "
            + "folder applies to new sessions; the permission mode, to resumed ones too."
    }

    static func folderHint(_ agents: [AgentKind], rules: String?) -> String {
        let start =
            if let agent = only(agents) {
                "\(agent.displayName) starts here. Add rules and skills to this folder"
                    + (rules.map { ": its \($0)" } ?? "")
            } else {
                "Agents start here. Add rules and skills to this folder: \(SharedAgentFiles.rules) and "
                    + "\(SharedAgentFiles.skills), for every agent"
            }
        return "\(start). New sessions use it; earlier ones keep their folder."
    }

    static func folderQuestion(_ agents: [AgentKind]) -> String {
        only(agents).map { "Choose the folder \($0.displayName) starts in" } ?? "Choose the folder agents start in"
    }

    private static func only(_ agents: [AgentKind]) -> AgentKind? { agents.count == 1 ? agents.first : nil }
}

extension SettingsModel {
    var scratchAgents: [AgentKind] {
        let choices = app.scratch.agentChoices(onServer: false)
        return AgentKind.offered.filter(choices.contains)
    }

    /// The folder new Scratch sessions start in, `~/…` for one in the home folder.
    var scratchFolderText: String {
        PathKey.tilde(app.scratch.folderFromSettings, home: .homeDirectory)
    }

    /// True while the settings name no Scratch folder of their own.
    var usesDefaultScratchFolder: Bool {
        settings.scratch.folder?.trimmingCharacters(in: .whitespaces).isEmpty ?? true
    }

    /// Makes `folder` the one new Scratch sessions start in; `nil` for the default one.
    func useScratchFolder(_ folder: URL?) {
        let setting = folder.flatMap(app.scratch.folderSetting(naming:))
        update { $0.scratch.folder = setting }
    }
}

/// The folder's path with Change… and, for a folder of the user's, Use default.
struct ScratchFolderControl: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Text(model.scratchFolderText)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(model.scratchFolderText)
            SettingsLink(title: SettingsWords.change, hovers: true) { choose() }.fixedSize()
            if !model.usesDefaultScratchFolder {
                SettingsLink(title: SettingsWords.useDefault, hovers: true) { model.useScratchFolder(nil) }.fixedSize()
            }
        }
        .frame(minHeight: DesignTokens.Size.control)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FinderPaths.panelStart(model.app.scratch.folderFromSettings)
        panel.message = ScratchSettingsText.folderQuestion(model.scratchAgents)
        panel.prompt = "Use"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in model.useScratchFolder(url) }
        }
    }
}

/// The dropdown of an agent's permission mode and what the mode does, as a warning for the unsafe one.
struct ScratchModeControl: View {
    /// The modes in the order of the list, the unsafe one behind a divider, with its note.
    static func options(_ modes: [AgentPermissionMode]) -> [SettingsOption] {
        let safe = modes.filter { !$0.isUnsafe }
        return (safe + modes.filter(\.isUnsafe)).map { mode in
            SettingsOption(
                id: mode.id.rawValue,
                label: mode.label,
                note: mode.isUnsafe ? SettingsWords.unsafeMode : nil,
                noteColor: mode.isUnsafe ? Theme.Color.statusWaiting : nil,
                isSeparated: mode == safe.last
            )
        }
    }

    var model: SettingsModel
    var agent: AgentKind
    @Binding var isOpen: Bool
    @Environment(\.settingsFonts) private var fonts

    private var modes: [AgentPermissionMode] { agent.permissionModes }
    private var selected: AgentPermissionMode.Name { model.settings.scratch[permissionModeOf: agent] }
    private var mode: AgentPermissionMode? {
        modes.first { $0.id == selected } ?? modes.first { $0.id == .manual }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            SettingsSelect(
                options: Self.options(modes),
                selected: (mode?.id ?? selected).rawValue,
                isOpen: $isOpen
            ) { id in
                model.update { $0.scratch[permissionModeOf: agent] = AgentPermissionMode.Name(rawValue: id) }
            }
            // The open list covers the hint under it.
            .zIndex(1)
            if let mode { explanation(of: mode) }
        }
    }

    private func explanation(of mode: AgentPermissionMode) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s6) {
            if mode.isUnsafe {
                SettingsIcon(.warning)
                    .icon(size: ScratchSettingsMetrics.warningIcon, color: Theme.Color.statusWaiting.color)
                    .padding(.top, ScratchSettingsMetrics.warningTop)
            }
            Text(mode.explanation)
                .font(fonts.small)
                .foregroundStyle((mode.isUnsafe ? Theme.Color.statusWaiting : Theme.Color.textMuted).color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: SettingsMetrics.hintWidth, alignment: .leading)
    }
}
