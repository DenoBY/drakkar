import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// `Stored in [Only me | Project]`, Committed / Kept local for the file, and what that means; the line under it
/// names the machine.
struct StoredInField: View {
    @Bindable var form: WorkspaceSettingsForm
    var machines: WorkspaceSettingsMachines
    /// This Mac → Project: asks first when `.drakkar/workspace/` has scripts git does not track.
    var moveToProject: () -> Void
    /// Project → This Mac: asks before the file is deleted.
    var moveToThisMac: () -> Void
    @Environment(\.settingsFonts) private var fonts

    /// The project lives on several machines: the line under it begins with what each machine keeps.
    private var isSplit: Bool { machines.showsMachines }

    var body: some View {
        // The line is a part's own, as in the rest of the part.
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.fieldGap) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text("Stored in").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color).fixedSize()
                KitSegmented(
                    options: [
                        SettingsSegment(
                            id: StoredIn.thisMac.rawValue,
                            label: "Only me",
                            isEnabled: !form.isOverridden,
                            hint: "Runs without asking"
                        ),
                        SettingsSegment(
                            id: StoredIn.project.rawValue,
                            label: "Project",
                            isEnabled: !form.isOverridden,
                            hint: "Kept in \(WorkspaceConfig.relativePath) in the project"
                        ),
                    ],
                    selected: (form.isFromRepository ? StoredIn.project : StoredIn.thisMac).rawValue
                ) { id in
                    store(in: StoredIn(rawValue: id) ?? .thisMac)
                }
                // The folder without git has no git to commit its file to.
                if form.isFromRepository, form.place != .folder {
                    SettingsSelect(
                        options: [
                            SettingsOption(id: WorkspaceFileSharing.committed.rawValue, label: "Committed"),
                            SettingsOption(
                                id: WorkspaceFileSharing.keptLocal.rawValue,
                                label: "Kept local",
                                isEnabled: form.drakkarFolder.isTracked != true
                            ),
                        ],
                        selected: form.sharing.rawValue,
                        footnote: WorkspaceSettingsForm.sharingFootnote(form.drakkarFolder),
                        width: WorkspaceSettingsMetrics.sharingWidth,
                        height: WorkspaceSettingsMetrics.sharingHeight,
                        isOpen: $form.isSharingMenuOpen
                    ) { id in
                        form.setSharing(WorkspaceFileSharing(rawValue: id) ?? .committed)
                    }
                }
                Spacer(minLength: 0)
            }
            // The Committed list opens over the line under it.
            .zIndex(1)
            Text(isSplit ? WorkspaceSettingsForm.machineLead + " " + storedInLine : storedInLine)
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private enum StoredIn: String {
        case thisMac
        case project
    }

    private func store(in place: StoredIn) {
        guard !form.isOverridden else { return }
        switch (place, form.isFromRepository) {
        case (.project, false): moveToProject()
        case (.thisMac, true): moveToThisMac()
        default: break
        }
    }

    private var storedInLine: String {
        WorkspaceSettingsForm.storedInLine(
            isFromRepository: form.isFromRepository,
            sharing: form.sharing,
            folder: form.drakkarFolder,
            name: form.projectName,
            place: form.place,
            machine: machines.showsMachines ? machines.machine?.inSentence : nil
        )
    }
}
