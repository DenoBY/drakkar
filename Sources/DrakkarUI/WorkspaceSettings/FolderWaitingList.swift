import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// What the projects of a folder of several repositories wait for, on the folder's item: `2 projects wait
/// for you`, then each project's Allow box, then the note about synced and copied files with Allow all.
///
/// A box names the project as a link to its item, its commands as its own box shows them, the user's edits
/// made there with `Your edit: Allow saves it`, or its commands whose scripts changed with `Changed since you
/// approved`, then `Sync` with its synced lines git sees and `Copy` with the
/// files git sees of its copied lines. With one project its Allow is the primary button and there is no
/// Allow all.
struct FolderWaitingList: View {
    var selection: WorkspaceSettingsSelection
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let projects = selection.waitingProjects
        let many = projects.count > 1
        VStack(alignment: .leading, spacing: 0) {
            AllowBoxHead(text: WorkspaceSettingsForm.waitingHead(projects.count))
            ForEach(Array(projects.enumerated()), id: \.element.index) { offset, project in
                box(project, isPrimary: !many)
                    .padding(.top, offset == 0 ? DesignTokens.Space.s6 : WorkspaceSettingsMetrics.fieldGap)
            }
            HStack(spacing: DesignTokens.Space.s12) {
                AllowBoxCaption(text: WorkspaceSettingsForm.waitingNote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if many {
                    KitButton(title: WorkspaceSettingsForm.allowAllTitle, style: .primary, action: selection.allowAll)
                }
            }
            .padding(.top, DesignTokens.Space.s8)
        }
    }

    private func box(_ project: WaitingProject, isPrimary: Bool) -> some View {
        let selection = selection
        return SettingsAllowBox(
            allowTitle: WorkspaceSettingsForm.waitingAllowTitle(project.waits),
            isPrimary: isPrimary,
            allow: { selection.allow(project) },
            head: {
                SettingsLink(title: project.name, font: fonts.mono, hovers: true) {
                    selection.selectOnceRead(project.index)
                }
            },
            content: {
                if let commands = project.waits.commands {
                    let shown = WorkspaceSettingsForm.allowCommands(commands, edited: project.edited)
                    ForEach(shown, id: \.command) { command in
                        if let text = command.text {
                            label(command.label)
                            line(text)
                        } else {
                            label(WorkspaceSettingsForm.removedCommandLine(command.label))
                        }
                        if command.isEdited { AllowBoxCaption(text: WorkspaceSettingsForm.yourEditCaption) }
                    }
                }
                if let changed = project.waits.changedScripts {
                    ForEach(WorkspaceSettingsForm.allowCommands(changed.commands), id: \.command) { command in
                        label(command.label)
                        if let text = command.text { line(text) }
                    }
                    AllowBoxCaption(text: WorkspaceSettingsForm.changedScriptsNote(changed.files))
                        .padding(.top, DesignTokens.Space.s4)
                }
                if !project.waits.sync.isEmpty {
                    label(WorkspaceSettingsForm.syncCaption)
                    ForEach(project.waits.sync, id: \.self) { path in line(path) }
                }
                let copied = project.waits.copiedPaths
                if !copied.isEmpty {
                    label(WorkspaceSettingsForm.copyCaption)
                    ForEach(copied, id: \.self) { path in line(path) }
                }
            }
        )
    }

    /// A command's label, `Sync` or `Copy`, as the project's own box shows it.
    private func label(_ text: String) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .padding(.top, DesignTokens.Space.s4)
    }

    /// A command or a path in mono, without the frame of a field.
    private func line(_ text: String) -> some View {
        Text(text)
            .font(fonts.mono)
            .lineSpacing(WorkspaceSettingsMetrics.fieldLine - DesignTokens.Text.small.lineHeight)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

extension WorkspaceSettingsForm {
    /// Over the folder's boxes: `1 project waits for you`, `2 projects wait for you`.
    static func waitingHead(_ count: Int) -> String {
        plural(count, "project") + (count == 1 ? " waits for you" : " wait for you")
    }

    /// The button of a project's box on the folder's item: Allow for its commands and lines, Ignore on this
    /// Mac when only lines wait.
    static func waitingAllowTitle(_ waits: ProjectWaits) -> String {
        waits.commands == nil && waits.changedScripts == nil ? ignoreTitle : "Allow"
    }

    /// The label over the synced lines of a project's box.
    static let syncCaption = "Sync"
    /// The label over the files of a project's copied lines in its box, under the synced lines.
    static let copyCaption = "Copy"

    /// A command that clears the user's, in one line of a box: `Teardown · removed`.
    static func removedCommandLine(_ label: String) -> String {
        "\(label) · \(clearedCommandText)"
    }

    /// Allow all under the folder's boxes.
    static let allowAllTitle = "Allow all"

    /// Under the folder's boxes, beside Allow all: where the lines go.
    static let waitingNote = "Synced and copied files go to .git/info/exclude on this Mac."
}
