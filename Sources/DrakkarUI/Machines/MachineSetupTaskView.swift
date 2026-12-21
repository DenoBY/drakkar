import DrakkarCore
import DrakkarState
import SwiftUI

/// The card of one thing to change on a server set up before, as a link of its page opens it: what the setup's step
/// shows of it, without the steps, and Done.
struct MachineSetupTaskView: View {
    @Bindable var model: MachineSetupModel
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name, email
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let task = model.task {
                SetupCardHeader(title: task.title(on: model.machine), subtitle: task.subtitle(on: model.machine) ?? "")
                MachineCardBody {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.s12) { content(task) }
                        .padding(DesignTokens.Space.s16)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Theme.Color.borderDivider.color.frame(height: 1)
            CardFooter(hints: model.taskHints) {
                EmptyView()
            } buttons: {
                if model.task == .commits {
                    KitButton(title: "Done", style: .primary, isEnabled: model.canFinish) { model.finish() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    KitButton(title: "Done", style: .primary) { model.finish() }
                }
            }
        }
        .frame(width: MachineSetupMetrics.taskWidth)
        .background(Theme.Color.surfaceChrome.color)
    }

    @ViewBuilder
    private func content(_ task: SetupTask) -> some View {
        switch task {
        case .gitAccess: SetupGitKey(model: model)
        case .signIn: signIn
        case .commits: commits
        case .addProject: addProject
        case .fix(let kind): fix(kind)
        }
    }

    // MARK: - Claude sign-in

    @ViewBuilder private var signIn: some View {
        if let signedIn = model.signedIn {
            HStack(spacing: DesignTokens.Space.s8) {
                Text.agentMark(.claude, font: fonts.nsFont(DesignTokens.Text.body)).frame(width: MachineMetrics.icon)
                MachineText.spans(
                    [
                        .init(text: "\(signedIn.method.title) · \(signedIn.account)", color: Theme.Color.textPrimary),
                        .init(
                            text: model.signedInNow ? "  · signed in just now" : "  · signed in",
                            color: Theme.Color.textMuted
                        ),
                    ],
                    font: fonts.field
                )
            }
            .frame(minHeight: MachineSetupMetrics.rowHeight)
        }
        Text(model.signedIn == nil ? "How Claude agents on the server sign in" : "Sign in again")
            .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
        SetupSignInWays(model: model, signsInBeside: true)
    }

    // MARK: - Commits as

    @ViewBuilder private var commits: some View {
        MachineText.rich(
            "The name and email of commits the server's agents make: `git config --global` on the server.",
            fonts: fonts
        )
        .foregroundStyle(Theme.Color.textBody.color)
        .fixedSize(horizontal: false, vertical: true)
        identityField("Name", text: $model.commitName, field: .name)
        identityField("Email", text: $model.commitEmail, field: .email)
    }

    private func identityField(_ label: String, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: MachineSetupMetrics.fieldLabelWidth, alignment: .leading)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .focused($focus, equals: field)
                .onSubmit { model.finish() }
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: DesignTokens.Size.field)
                .modifier(SettingsFieldBackground(focused: focus == field))
        }
    }

    // MARK: - Add a project to

    @ViewBuilder private var addProject: some View {
        if model.projects.isEmpty {
            SetupNote("No project of Welcome has an origin yet: Add to clones a project from its origin.")
        } else {
            Text(
                "Projects of Welcome with an origin. Add… picks how it gets to the server: clone, send from this Mac, "
                    + "or a folder that's there."
            )
            .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(model.projects.enumerated()), id: \.element.id) { index, choice in
                    if index > 0 { Theme.Color.borderDivider.color.frame(height: 1) }
                    projectRow(choice)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color)
            )
        }
    }

    /// A project of Welcome: one the server has greyed with `on the server`, else Add… at the row's end.
    private func projectRow(_ choice: SetupProjectChoice) -> some View {
        let there = model.projectsThere.contains(choice.name)
        return HStack(spacing: DesignTokens.Space.s10) {
            MachineIcon(icon: .folder, color: there ? Theme.Color.textFaint : Theme.Color.textMuted)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                Text(choice.name).font(fonts.font(DesignTokens.Text.rowStrong))
                    .foregroundStyle((there ? Theme.Color.textFaint : Theme.Color.textPrimary).color)
                Text(choice.origin).font(fonts.monoSmall)
                    .foregroundStyle((there ? Theme.Color.textFaint : Theme.Color.textMuted).color)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: DesignTokens.Space.s8)
            if there {
                Text("on the server").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
            } else {
                SettingsLink(title: "Add…", font: fonts.field) { model.add(choice.name) }
            }
        }
        .padding(.horizontal, DesignTokens.Space.s12)
        .padding(.vertical, DesignTokens.Space.s6)
        .frame(minHeight: MachineSetupMetrics.projectRowHeight)
    }

    // MARK: - Fix on

    @ViewBuilder
    private func fix(_ kind: ServerRequirement.Kind) -> some View {
        if let requirement = model.requirements.first(where: { $0.kind == kind && $0.command != nil }) {
            SetupFixBlock(model: model, requirement: requirement, cancels: false)
        } else if let requirement = model.requirements.first(where: { $0.kind == kind }) {
            HStack(spacing: DesignTokens.Space.s8) {
                MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                Text(requirement.title).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
        } else {
            SetupNote("The server has nothing to fix there.")
        }
    }
}
