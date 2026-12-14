import AppKit
import DrakkarCore
import DrakkarModel
import SwiftUI

/// Sizes of Settings › Scratch: the warning sign on the first line of the hint.
private enum ScratchSettingsMetrics {
    static let warningIcon: CGFloat = 12
    static let warningTop: CGFloat = DesignTokens.Space.s3
}

extension AgentPermissionMode {
    /// The mode's name in the list.
    var label: String {
        switch self {
        case .manual: "Manual"
        case .acceptEdits: "Accept edits"
        case .auto: "Auto"
        case .dontAsk: "Don't ask"
        case .plan: "Plan"
        case .bypassPermissions: "Bypass permissions"
        }
    }

    /// What the mode does, under the list.
    var explanation: String {
        switch self {
        case .manual: "Asks before edits and commands."
        case .acceptEdits: "Edits files and runs common file commands without asking; asks before other commands."
        case .auto: "A safety check reviews each action and blocks risky ones. Needs a supported model and plan."
        case .dontAsk: "Never asks. Anything not already allowed is refused."
        case .plan: "Reads and proposes changes; edits nothing until you approve."
        case .bypassPermissions: "Skips prompts and safety checks. Use only in an isolated environment."
        }
    }

    /// True for the mode that goes last in the list, behind a divider, and warns under it.
    var isUnsafe: Bool { self == .bypassPermissions }
}

extension SettingsModel {
    /// The folder new Scratch sessions start in, `~/…` for one in the home folder.
    var scratchFolderText: String {
        var path = app.scratch.folderFromSettings.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (path as NSString).abbreviatingWithTildeInPath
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
            SettingsLink(title: "Change…", hovers: true) { choose() }.fixedSize()
            if !model.usesDefaultScratchFolder {
                SettingsLink(title: "Use default", hovers: true) { model.useScratchFolder(nil) }.fixedSize()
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
        panel.message = "Choose the folder \(AgentKind.defaultAgent.name) starts in"
        panel.prompt = "Use"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in model.useScratchFolder(url) }
        }
    }
}

/// The permission mode's dropdown and what the mode does, as a warning for the unsafe one.
struct ScratchModeControl: View {
    /// The modes in the order of the list, the unsafe one behind a divider, with its note.
    static let options: [SettingsOption] = {
        let safe = AgentPermissionMode.allCases.filter { !$0.isUnsafe }
        return (safe + AgentPermissionMode.allCases.filter(\.isUnsafe)).map { mode in
            SettingsOption(
                id: mode.rawValue,
                label: mode.label,
                note: mode.isUnsafe ? "unsafe" : nil,
                noteColor: mode.isUnsafe ? Theme.Color.statusWaiting : nil,
                isSeparated: mode == safe.last
            )
        }
    }()

    var model: SettingsModel
    @Binding var isOpen: Bool
    @Environment(\.settingsFonts) private var fonts

    private var mode: AgentPermissionMode { model.settings.scratch.permissionMode }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            SettingsSelect(options: Self.options, selected: mode.rawValue, isOpen: $isOpen) { id in
                guard let picked = AgentPermissionMode(rawValue: id) else { return }
                model.update { $0.scratch.permissionMode = picked }
            }
            // The open list covers the hint under it.
            .zIndex(1)
            HStack(alignment: .top, spacing: DesignTokens.Space.s6) {
                if mode.isUnsafe {
                    SettingsIcon(data: Icon.warning.pathData)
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
}
