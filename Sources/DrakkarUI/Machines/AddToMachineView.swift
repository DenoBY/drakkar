import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// Sizes of Add to <machine>: a 600-wide card, options with 10 inside.
enum AddToMachineMetrics {
    static let width = Scale.length(600)
    static let optionPadding: CGFloat = DesignTokens.Space.s10
    static let labelWidth = Scale.length(56)
    /// The ring of a way: a thick accent ring when picked, a thin border otherwise.
    static let radioOn: CGFloat = 4
    static let radioOff: CGFloat = 1
}

/// The Add to <machine> card.
struct AddToMachineView: View {
    @Bindable var model: AddToMachineModel
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var pathFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s10) {
                Text("Add \(model.project) to \(model.machine)").font(fonts.title)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                Text(model.subtitle).font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DesignTokens.Space.s16)
            .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            MachineCardBody {
                VStack(alignment: .leading, spacing: MachineMetrics.blockGap) { content }
                    .padding(.horizontal, DesignTokens.Space.s16)
                    .padding(.top, MachineMetrics.bodyTop)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            CardFooter(hints: model.hints) {
                EmptyView()
            } buttons: {
                buttons
            }
        }
        .frame(width: AddToMachineMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }

    @ViewBuilder private var content: some View {
        if let folder = model.folderWithoutGit {
            noGit(folder)
        } else {
            switch model.stage {
            case .choose: choose
            case .cloning(let share, let line): cloning(share, line)
            case .sending(let steps): sending(steps)
            case .done(let path, let head): done(path, head)
            }
        }
    }

    // MARK: - Choose

    @ViewBuilder private var choose: some View {
        VStack(spacing: DesignTokens.Space.s8) {
            option(
                .clone,
                title: "Clone from origin",
                tag: "recommended",
                text: "\(model.machine) clones it itself. Files download as they're needed (partial clone), so it's "
                    + "quick even for a big history."
            )
            option(
                .send,
                title: "Send from \(model.source)",
                text: "When \(model.machine) can't reach origin. \(model.source.capitalizedFirst) packs the repository "
                    + "(git bundle) and sends it over ssh; origin is set to the same URL."
            )
            option(
                .folder,
                title: "Use a folder on \(model.machine)",
                text: "The repository is there already. Drakkar checks it's \(model.project): a shared first commit "
                    + "or the same origin."
            )
        }
        HStack(spacing: DesignTokens.Space.s8) {
            Text("Folder").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: AddToMachineMetrics.labelWidth, alignment: .leading)
            TextField("", text: $model.path)
                .textFieldStyle(.plain)
                .literalText()
                .font(fonts.mono)
                .focused($pathFocused)
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: MachineMetrics.buttonRowField)
                .modifier(SettingsFieldBackground(focused: pathFocused))
                .onSubmit { model.pathChanged() }
            KitButton(title: "Choose…") { model.chooseFolder() }
        }
        if let check = model.folderCheck, model.problem == nil {
            Text("✓ \(check)").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
        }
        problem
    }

    private func option(_ way: AddWay, title: String, tag: String? = nil, text: String) -> some View {
        let isOn = model.way == way
        let reason = model.reasonOff(way)
        return HStack(alignment: .top, spacing: DesignTokens.Space.s10) {
            Circle()
                .strokeBorder(
                    (isOn ? Theme.Color.accent : Theme.Color.borderControl).color,
                    lineWidth: isOn ? AddToMachineMetrics.radioOn : AddToMachineMetrics.radioOff
                )
                .frame(width: Metrics.checkboxSize, height: Metrics.checkboxSize)
                .padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(title).font(fonts.field).fontWeight(.semibold)
                        .foregroundStyle((reason == nil ? Theme.Color.textPrimary : Theme.Color.textDisabled).color)
                    if let tag { Text(tag).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color) }
                }
                Text(reason ?? text).font(fonts.small)
                    .foregroundStyle((isOn ? Theme.Color.textBody : Theme.Color.textMuted).color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(AddToMachineMetrics.optionPadding)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill((isOn ? Theme.Color.surfaceSelected : Theme.Color.surfaceChrome).color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((isOn ? Theme.Color.accent : Theme.Color.borderDivider).color)
        )
        .contentShape(Rectangle())
        .clickablePointer(enabled: reason == nil)
        .onTapGesture { model.pick(way) }
        // VoiceOver picks a way as a click does.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.pick(way) }
    }

    @ViewBuilder private var problem: some View {
        if case .noOriginAccess(let output) = model.problem {
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                Text("\(model.machine) can't reach origin").font(fonts.field)
                    .foregroundStyle(Theme.Color.statusError.color)
                CommandBox(text: output)
                HStack(spacing: DesignTokens.Space.s12) {
                    SettingsLink(title: "Set up git access…", font: fonts.field) { model.setUpGitAccess() }
                    SettingsLink(title: "Send from \(model.source) instead", font: fonts.field) { model.sendInstead() }
                }
            }
        } else if case .failed(let words) = model.problem, words.contains(where: \.isNewline) {
            // Git said more than a line: its output as GitErrorView shows it, with Copy.
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                Text("Couldn't add \(model.project) to \(model.machine)").font(fonts.field)
                    .foregroundStyle(Theme.Color.statusError.color)
                CommandBox(text: words)
            }
        } else if let text = model.problemText {
            ProblemBox(reason: text.reason, detail: text.detail)
        } else if let wait = model.waitText {
            Text(wait).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
        }
    }

    // MARK: - Progress

    @ViewBuilder private func cloning(_ share: Double, _ line: String) -> some View {
        MachineText.rich(
            "Cloning from origin into `\(model.path)` on \(model.machine)",
            fonts: fonts
        )
        .foregroundStyle(Theme.Color.textPrimary.color)
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Color.surfacePressed.color)
                Capsule().fill(Theme.Color.statusWorking.color).frame(width: geometry.size.width * share)
            }
        }
        .frame(height: MoveSheetMetrics.progressHeight)
        Text(line).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
        note(
            "Backlog and shared settings of \(model.project) arrive with the first sync. Setup on \(model.machine) is "
                + "empty until you set it."
        )
    }

    @ViewBuilder private func sending(_ steps: [InstallItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps) { step in
                HStack(spacing: DesignTokens.Space.s10) {
                    Group {
                        switch step.progress {
                        case .done: MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                        case .running: Spinner()
                        default: StatusDot(style: .idle, size: Metrics.dotSmall)
                        }
                    }
                    .frame(width: MachineMetrics.icon)
                    Text(step.title).font(fonts.field).foregroundStyle(
                        (step.progress == .waiting ? Theme.Color.textMuted : Theme.Color.textBody).color
                    )
                    Spacer(minLength: DesignTokens.Space.s8)
                    Text(step.detail).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                }
                .frame(height: MoveSheetMetrics.stepHeight)
                if case .running(let share) = step.progress, share > 0 {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.Color.surfacePressed.color)
                            Capsule().fill(Theme.Color.statusWorking.color).frame(width: geometry.size.width * share)
                        }
                    }
                    .frame(height: MoveSheetMetrics.progressHeight)
                    .padding(.leading, MachineMetrics.icon + DesignTokens.Space.s10)
                }
            }
        }
        note(
            "Later commits reach \(model.machine) the same way: Send from \(model.source) in \(model.project)'s row in "
                + "Settings › Machines sends only what's new."
        )
        note("A dropped connection resumes from where it stopped.")
    }

    @ViewBuilder private func done(_ path: String, _ head: String) -> some View {
        HStack(spacing: DesignTokens.Space.s6) {
            MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
            Text("\(model.project) is on \(model.machine)").font(fonts.field).fontWeight(.semibold)
                .foregroundStyle(Theme.Color.textPrimary.color)
        }
        Text("\(path) · \(head)").font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
        note(
            "Workspace settings on \(model.machine) are empty: setup runs nothing until you set it. The first New "
                + "workspace there asks."
        )
    }

    @ViewBuilder private func noGit(_ folder: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            Text("\(model.project) has no git, so it lives on one machine").font(fonts.field)
                .foregroundStyle(Theme.Color.textPrimary.color)
            Text(
                "Drakkar moves code between machines only through git. Move the whole folder to \(model.machine), or "
                    + "make it a git repository to have it on both."
            )
            .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color))
    }

    // MARK: - Footer

    @ViewBuilder private var buttons: some View {
        if model.folderWithoutGit != nil {
            KitButton(title: "Cancel", style: .plain) { model.cancel() }
            KitButton(title: "git init…") { model.initializeGit() }
            KitButton(title: "Move to \(model.machine)…", style: .primary, isEnabled: false) {}
                .help("Move to… arrives with project moves; until then the button is there but greyed.")
        } else {
            switch model.stage {
            case .choose:
                KitButton(title: "Cancel", style: .plain) { model.cancel() }
                KitButton(title: model.actionTitle, style: .primary, isEnabled: model.canConfirm) { model.confirm() }
                    .keyboardShortcut(.defaultAction)
            case .cloning, .sending:
                KitButton(title: "Cancel") { model.cancel() }
            case .done:
                KitButton(title: "Done", style: .primary) { model.confirm() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension String {
    /// The text with its first letter in capitals: `this Mac` → `This Mac`.
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}
