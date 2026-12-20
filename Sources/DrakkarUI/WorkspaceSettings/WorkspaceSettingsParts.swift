import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// The help behind an ⓘ beside a field's name.
enum WorkspaceSettingsHelp {
    /// Beside Setup: the ports each workspace gets and the variables the commands get.
    case commands
    /// Beside the copy list: what copy and sync do.
    case copy
    /// Beside the files on every machine: what copy and sync do, and how those files stay the same.
    case sharedCopy

    /// What VoiceOver reads the ⓘ and its help as.
    var title: String {
        switch self {
        case .commands: WorkspaceSettingsForm.commandsHelpTitle
        case .copy, .sharedCopy: WorkspaceSettingsForm.copyHelpTitle
        }
    }

    /// The paragraphs of the help for what `form` shows.
    @MainActor
    func paragraphs(_ form: WorkspaceSettingsForm) -> [String] {
        switch self {
        case .commands: WorkspaceSettingsForm.commandsHelp(place: form.place, name: form.projectName)
        case .copy:
            form.place == .folder
                ? [WorkspaceSettingsForm.folderCopyNote(form.projectName)] : WorkspaceSettingsForm.copyHelp
        case .sharedCopy:
            (form.place == .folder
                ? [WorkspaceSettingsForm.folderCopyNote(form.projectName)] : WorkspaceSettingsForm.copyHelp)
                + [WorkspaceSettingsForm.sharedHelp]
        }
    }
}

/// ⓘ after a field's name: the pointer resting on it shows its help under it, a click keeps the help; it stays lit
/// while the help is shown.
struct WorkspaceSettingsHelpButton: View {
    var help: WorkspaceSettingsHelp
    var form: WorkspaceSettingsForm
    @State private var trigger = InfoPopoverTrigger()

    var body: some View {
        SettingsIconButton(
            icon: .info,
            name: help.title,
            side: WorkspaceSettingsMetrics.infoSide,
            iconSize: WorkspaceSettingsMetrics.portsIcon,
            isLit: trigger.isOpen,
            hasTooltip: false,
            action: trigger.click
        )
        .background(InfoAnchor(trigger: trigger, name: help.title, popover: popover))
    }

    private func popover() -> InfoPopover {
        InfoPopover(title: help.title, paragraphs: help.paragraphs(form), width: WorkspaceSettingsMetrics.infoWidth)
    }
}

/// The line being dragged to the other group of the files.
struct CopyDrag: Equatable {
    var row: WorkspaceCopyRow
    /// The pointer, in ``WorkspaceFilesPart/filesSpace``.
    var point: CGPoint
    /// The group a drop now goes to: true for the shared lines, false for the machine's own, `nil` for neither.
    var target: Bool?
    /// True when a drop on the other group does something (``WorkspaceSettingsMachines/canDrop(_:)``): only then it
    /// is lit.
    var canDrop = true
}

/// Add file or folder at the end of a group of the files, its menu opening under it.
struct AddCopyRow: View {
    var shared: Bool
    var open: (NSView?) -> Void
    @Environment(\.settingsFonts) private var fonts
    @State private var anchor = MenuAnchorBox()

    var body: some View {
        Button {
            open(anchor.view)
        } label: {
            HStack(spacing: DesignTokens.Space.s6) {
                SettingsIcon(data: Icon.plus.pathData)
                    .icon(size: WorkspaceSettingsMetrics.addIcon, color: Theme.Color.accentText.color)
                Text("Add file or folder").font(fonts.field).foregroundStyle(Theme.Color.accentText.color)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
            .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .help(shared ? WorkspaceSettingsForm.addSharedHint : WorkspaceSettingsForm.addHint)
        .accessibilityLabel(shared ? WorkspaceSettingsForm.addSharedLabel : "Add file or folder")
        .background(MenuAnchor(box: anchor))
    }
}

/// The items of Send to of a line of a machine's own list.
enum SendMenuLink {
    /// An item per choice, the one to all of them under a divider.
    static func entries(_ choices: [CopySendChoice], send: @escaping ([Int]) -> Void) -> [MenuEntry] {
        choices.flatMap { choice -> [MenuEntry] in
            let item = MenuItem(choice.title, hint: choice.hint) { send(choice.targets) }
            return choice.targets.count > 1 ? [.divider, .item(item)] : [.item(item)]
        }
    }
}

/// A field's name, its ⓘ after it, and its caption under it; no line for an empty caption.
struct WorkspaceSettingsFieldHeader: View {
    var label: String
    var caption: String
    var help: WorkspaceSettingsHelp?
    /// What the help under ⓘ is about.
    var form: WorkspaceSettingsForm
    @Environment(\.settingsFonts) private var fonts

    init(_ label: String, caption: String, help: WorkspaceSettingsHelp?, form: WorkspaceSettingsForm) {
        self.label = label
        self.caption = caption
        self.help = help
        self.form = form
    }

    /// A field's name, its ⓘ after it, and its note under it as a line of its own.
    init(_ label: String, note: String, help: WorkspaceSettingsHelp? = nil, form: WorkspaceSettingsForm) {
        self.init(label, caption: WorkspaceSettingsForm.noteSentence(note), help: help, form: form)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            HStack(spacing: DesignTokens.Space.s6) {
                Text(label).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                if let help { WorkspaceSettingsHelpButton(help: help, form: form) }
            }
            if !caption.isEmpty {
                Text(caption)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The head of a part of the card: its name in caps as the sidebar's sections have it.
struct WorkspaceSettingsPartHead: View {
    var name: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(name)
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
            Spacer(minLength: 0)
        }
        .frame(minHeight: WorkspaceSettingsMetrics.partHeadHeight)
    }
}
