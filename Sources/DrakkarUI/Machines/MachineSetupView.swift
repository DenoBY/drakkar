import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of the server setup: a 780-wide card, its cards of one task 600 wide, the step list 180 wide with 30-point rows, the body at least 440
/// tall, requirement rows 30 tall, sign-in options `padding: 8px 10px`, git hostings in a 160-point column.
enum MachineSetupMetrics {
    static let width = Scale.length(780)
    static let listWidth = Scale.length(180)
    static let stepHeight: CGFloat = DesignTokens.Size.s30
    static let bodyMinHeight = Scale.length(440)
    static let rowHeight: CGFloat = DesignTokens.Size.s30
    static let optionInsets = EdgeInsets(
        top: DesignTokens.Space.s8,
        leading: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s8,
        trailing: DesignTokens.Space.s10
    )
    static let hostingWidth = Scale.length(196)
    static let hostingRowHeight = Scale.length(48)
    static let pageWidth = Scale.length(100)
    static let fieldLabelWidth = Scale.length(48)
    static let progressHeight: CGFloat = 4
    /// The empty circle of a skipped optional step, and the line of the steps' circles.
    static let skippedRing: CGFloat = 10
    static let ringLine: CGFloat = 1.5
    /// A card of one task, as wide as the setup's right part.
    static let taskWidth = Scale.length(600)
    /// The body of a card of one task while it loads.
    static let taskLoadingHeight = Scale.length(160)
    /// A project's row in Add a project to.
    static let projectRowHeight: CGFloat = DesignTokens.Size.s44
    static let radio: CGFloat = 14
    static let radioDot: CGFloat = 6
}

/// The setup card of a server after it is connected.
struct MachineSetupView: View {
    @Bindable var model: MachineSetupModel
    @Environment(\.settingsFonts) private var fonts
    /// The field with the keyboard, whose box has the accent border.
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case commitName, commitEmail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupCardHeader(subtitle: model.subtitle)
            SetupCardBody(model: model) {
                // The divider over the footer is always there: the steps' divider runs down to it.
                MachineCardBody(minHeight: MachineSetupMetrics.bodyMinHeight, marksOverflow: false) {
                    VStack(alignment: .leading, spacing: MachineMetrics.blockGap) { page }
                        .padding(DesignTokens.Space.s16)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Theme.Color.borderDivider.color.frame(height: 1)
            footer
        }
        .frame(width: MachineSetupMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }

    @ViewBuilder private var page: some View {
        switch model.step {
        case .requirements: requirements
        case .install: install
        case .signIn: signIn
        case .git: git
        case .project: project
        case .done: done
        }
    }

    // MARK: - Requirements

    private var requirements: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            VStack(spacing: 0) {
                ForEach(model.requirements) { requirement in requirementRow(requirement) }
            }
            ForEach(model.unmet) { requirement in SetupFixBlock(model: model, requirement: requirement) }
            // A fix that is done leaves nothing to run by hand.
            if model.unmet.contains(where: { $0.fix != .fixed }) {
                HStack(spacing: 0) {
                    Text("Or run the commands yourself, then ").font(fonts.field)
                        .foregroundStyle(Theme.Color.textMuted.color)
                    SettingsLink(title: "Check again", font: fonts.field) { model.checkAgain() }
                    Text(".").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
            // Downloading Claude Code and the sign-in go through it: it is chosen before Install.
            if let proxy = model.proxy, proxy.offersChoice { SetupProxyChoice(proxy: proxy) }
        }
    }

    private func requirementRow(_ requirement: ServerRequirement) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            verdictMark(requirement.verdict)
            Text(requirement.title).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            if requirement.verdict == .blocking {
                Text("blocks setup").font(fonts.monoSmall).foregroundStyle(Theme.Color.statusError.color)
            }
            Spacer(minLength: DesignTokens.Space.s8)
            Text(requirement.detail).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
        }
        .frame(height: MachineSetupMetrics.rowHeight)
    }

    private func verdictMark(_ verdict: ServerRequirement.Verdict) -> some View {
        Group {
            switch verdict {
            case .met: MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
            case .warning:
                Text("!").font(fonts.field).fontWeight(.bold).foregroundStyle(
                    Theme.Color.statusWaiting.color
                )
            case .blocking: MachineIcon(icon: .close, color: Theme.Color.statusError, size: MachineMetrics.mark)
            }
        }
        .frame(width: MachineMetrics.icon)
    }

    // MARK: - Install

    private var install: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            VStack(spacing: 0) {
                ForEach(model.installItems) { item in installRow(item) }
            }
            SetupNote(
                "Everything goes to `\(model.hostFolder)`. Your own claude on the server, if any, stays as it is: "
                    + "Drakkar's agents use their own copy and config, and Drakkar updates them."
            )
            SetupNote(
                "The host needs no internet for this: the binary comes from this Mac. Claude Code downloads from claude.ai."
            )
        }
    }

    private func installRow(_ item: InstallItem) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            HStack(spacing: DesignTokens.Space.s10) {
                Group {
                    switch item.progress {
                    case .done: MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                    case .running: Spinner()
                    case .waiting, .interrupted, .asking: StatusDot(style: .idle, size: Metrics.dotSmall)
                    case .failed: MachineIcon(icon: .close, color: Theme.Color.statusError, size: MachineMetrics.mark)
                    }
                }
                .frame(width: MachineMetrics.icon)
                Text(item.title).font(fonts.field).foregroundStyle(
                    (item.progress == .waiting ? Theme.Color.textMuted : Theme.Color.textBody).color
                )
                Spacer(minLength: DesignTokens.Space.s8)
                Text(progressText(item)).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
            .frame(height: MachineSetupMetrics.rowHeight)
            if case .running(let share) = item.progress {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Color.surfacePressed.color)
                        Capsule().fill(Theme.Color.statusWorking.color).frame(width: geometry.size.width * share)
                    }
                }
                .frame(height: MachineSetupMetrics.progressHeight)
                .padding(.leading, MachineMetrics.icon + DesignTokens.Space.s10)
            }
            if case .failed(let output) = item.progress {
                CommandBox(text: output).padding(.leading, MachineMetrics.icon + DesignTokens.Space.s10)
                    .padding(.top, MachineMetrics.commandGap - DesignTokens.Space.s4)
                // A download the proxy may have failed: it changes here, and the install goes again.
                if model.claudeDownloadFailed, item.id == model.installItems.last?.id, let proxy = model.proxy {
                    SetupProxyInstallLine(proxy: proxy).padding(.top, DesignTokens.Space.s4)
                }
            }
        }
    }

    private func progressText(_ item: InstallItem) -> String {
        if case .running(let share) = item.progress { return "\(Int((share * 100).rounded()))%" }
        return item.detail
    }

    // MARK: - Sign-in

    @ViewBuilder private var signIn: some View {
        if let signedIn = model.signedIn {
            HStack(spacing: DesignTokens.Space.s8) {
                MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                Text("Signed in as \(signedIn.account) · \(signedIn.method.title)")
                    .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                Spacer(minLength: 0)
                if model.choosesSignIn {
                    SettingsLink(title: "Keep this sign-in", font: fonts.field) { model.keepSignIn() }
                } else {
                    SettingsLink(title: "Change", font: fonts.field) { model.changeSignIn() }
                }
            }
            SetupNote("Drakkar checked `claude auth status` in its Claude config on the server.")
        }
        if model.choosesSignIn {
            Text(model.signedIn == nil ? "How Claude agents on the server sign in" : "Sign in another way")
                .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            SetupSignInWays(model: model)
        }
        CheckLine(
            title: "Sync my Claude instructions to the server",
            note: "CLAUDE.md, skills, agents and commands from this Mac's ~/.claude. Sign-in, history and "
                + "settings.json stay separate.",
            isOn: model.syncInstructions
        ) { model.syncInstructions.toggle() }
        CheckLine(
            title: "Sync connections to the server",
            note: "Values are stored as files only your user on the server can read. Turn it off any time in "
                + "Settings › Machines.",
            isOn: model.syncConnections
        ) { model.syncConnections.toggle() }
    }

    // MARK: - Git

    private var git: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            Text("How the server reaches origin — once, so its agents push while this Mac sleeps")
                .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            SetupGitKey(model: model)
            Theme.Color.borderDivider.color.frame(height: 1)
            Text("Commits on the server").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            HStack(spacing: DesignTokens.Space.s10) {
                identityField("Name", text: $model.commitName, field: .commitName)
                identityField("Email", text: $model.commitEmail, field: .commitEmail)
            }
            SetupNote("From this Mac's git config. Set on the server only where it's empty (`git config --global`).")
        }
    }

    private func identityField(_ label: String, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .focused($focus, equals: field)
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: DesignTokens.Size.field)
                .modifier(SettingsFieldBackground(focused: focus == field))
        }
    }

    // MARK: - Project

    private var project: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            Text("Put a project on the server").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            // Welcome may list dozens: the card's body scrolls them with the rest, no list cut off in a box of its own.
            ForEach(model.projects) { choice in projectRow(choice) }
            anotherProject
            SetupNote("How it gets there is the next sheet: clone, send from this Mac, or a folder that's there.")
        }
    }

    private func projectRow(_ choice: SetupProjectChoice) -> some View {
        let isOn = model.pickedProject == choice.name
        return HStack(alignment: .top, spacing: DesignTokens.Space.s10) {
            MachineIcon(icon: .folder, color: Theme.Color.textMuted).padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(choice.name).font(fonts.field).fontWeight(.semibold)
                        .foregroundStyle((isOn ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    Text(choice.origin).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                }
                Text(choice.note).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            }
            Spacer(minLength: 0)
        }
        .padding(MachineSetupMetrics.optionInsets)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isOn ? Theme.Color.surfaceSelected.color : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((isOn ? Theme.Color.accent : Theme.Color.borderControl).color)
        )
        .contentShape(Rectangle())
        .clickablePointer()
        .onTapGesture { model.pickedProject = choice.name }
    }

    /// Another project or folder…: Welcome, whose projects' menus add any of them, or a folder already there.
    private var anotherProject: some View {
        let isOn = model.pickedProject == MachineSetupModel.anotherProject
        return HStack(alignment: .top, spacing: DesignTokens.Space.s10) {
            MachineIcon(icon: .folder, color: Theme.Color.textMuted).padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                Text("Another project or folder…").font(fonts.field).fontWeight(.semibold)
                    .foregroundStyle((isOn ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                Text("Pick from Welcome, or a folder already on the server.").font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
            Spacer(minLength: 0)
        }
        .padding(MachineSetupMetrics.optionInsets)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isOn ? Theme.Color.surfaceSelected.color : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((isOn ? Theme.Color.accent : Theme.Color.borderControl).color)
        )
        .contentShape(Rectangle())
        .clickablePointer()
        .onTapGesture { model.pickedProject = MachineSetupModel.anotherProject }
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Done

    private var done: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            HStack(spacing: DesignTokens.Space.s8) {
                MachineIcon(icon: .check, color: Theme.Color.statusDone)
                Text("The server is ready").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            }
            .padding(.bottom, DesignTokens.Space.s6)
            ForEach(summary, id: \.text) { line in
                HStack(spacing: DesignTokens.Space.s10) {
                    Group {
                        if line.warns {
                            Text("!").font(fonts.field).fontWeight(.bold)
                                .foregroundStyle(Theme.Color.statusWaiting.color)
                        } else if let icon = line.icon {
                            MachineIcon(icon: icon)
                        } else {
                            Text.agentMark(.claude, font: fonts.nsFont(DesignTokens.Text.body))
                        }
                    }
                    .frame(width: MachineMetrics.icon)
                    Text(line.text).font(fonts.field)
                        .foregroundStyle((line.muted ? Theme.Color.textMuted : Theme.Color.textBody).color)
                    Spacer(minLength: 0)
                    if line.warns {
                        Text("Settings › Machines").font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                    }
                }
                .frame(height: MachineSetupMetrics.rowHeight)
            }
            SetupNote(
                model.placedProject.map { "New workspace in \($0.name) now offers the server as a place to run." }
                    ?? "The server's page in Settings › Machines sets up the rest any time."
            )
            .padding(.top, DesignTokens.Space.s6)
        }
    }

    private struct SummaryLine {
        var icon: Icon?
        var text: String
        var warns = false
        /// A step left for later: the server's page sets it up.
        var muted = false
    }

    private var summary: [SummaryLine] {
        var lines: [SummaryLine] = []
        let versions = model.installItems.compactMap { item -> String? in
            ["Upload ", "Install "].first { item.title.hasPrefix($0) }.map { String(item.title.dropFirst($0.count)) }
        }
        if !versions.isEmpty { lines.append(SummaryLine(icon: .server, text: versions.joined(separator: " · "))) }
        if let signedIn = model.signedIn {
            lines.append(SummaryLine(icon: nil, text: "\(signedIn.method.title) · \(signedIn.account)"))
        }
        let access = model.hostings.compactMap { hosting -> String? in
            switch hosting.access {
            case .fetchAndPush, .keyAccepted: "✓ \(hosting.host)"
            case .denied: "✕ \(hosting.host)"
            case .unchecked, .checking: nil
            }
        }
        if !model.isDone(.git) {
            lines.append(
                SummaryLine(icon: .key, text: "Git access skipped · set it up from the server's page", muted: true)
            )
        } else if !model.serverKey.isEmpty {
            lines.append(SummaryLine(icon: .key, text: (["Key for this server"] + access).joined(separator: " · ")))
        }
        if let placed = model.placedProject {
            lines.append(SummaryLine(icon: .folder, text: "\(placed.name) · \(placed.path)"))
        } else if !model.isDone(.project) {
            lines.append(
                SummaryLine(icon: .folder, text: "No project yet · add one from the server's page", muted: true)
            )
        }
        for requirement in model.requirements where requirement.verdict == .warning {
            lines.append(SummaryLine(icon: nil, text: requirement.title, warns: true))
        }
        return lines
    }

    // MARK: - Footer

    private var footer: some View {
        CardFooter(hints: model.hints) {
            EmptyView()
        } buttons: {
            if model.hasCancelSetup {
                KitButton(title: "Cancel setup", style: .plain) { model.cancelSetup() }
            }
            if let skip = model.skipTitle {
                KitButton(title: skip, style: .plain) { model.skip() }
            }
            if model.hasBack {
                KitButton(title: "Back", style: .plain) { model.back() }
            }
            KitButton(title: model.actionTitle, style: .primary, isEnabled: model.canConfirm) { model.confirm() }
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// The card's title, `Set up server` and the server's address after it, over a divider; a card of one task has its
/// own title and the server's name.
struct SetupCardHeader: View {
    var title = "Set up server"
    var subtitle: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s10) {
                Text(title).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                Text(subtitle).font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DesignTokens.Space.s16)
            .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
        }
    }
}

/// The body of the setup card: the steps on the left, their divider down to the one over the footer, and `page` on
/// the right.
struct SetupCardBody<Page: View>: View {
    var model: MachineSetupModel?
    @ViewBuilder var page: Page

    var body: some View {
        page
            .padding(.leading, MachineSetupMetrics.listWidth + 1)
            .overlay(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 0) {
                    SetupStepList(model: model)
                    Theme.Color.borderDivider.color.frame(width: 1)
                }
            }
    }
}

/// The steps on the left of the card; greyed and still while the setup is not there yet.
struct SetupStepList: View {
    var model: MachineSetupModel?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            ForEach(SetupStep.listed, id: \.self) { step in SetupStepRow(model: model, step: step) }
        }
        .padding(DesignTokens.Space.s10)
        .frame(width: MachineSetupMetrics.listWidth, alignment: .topLeading)
    }
}

/// A step of the list: the one shown on the selected fill with the accent dot, a done one ticked, a skipped optional
/// one with an empty faint circle and `skipped`, one out of reach greyed; a step that opens lights up under the pointer.
private struct SetupStepRow: View {
    var model: MachineSetupModel?
    var step: SetupStep
    @Environment(\.settingsFonts) private var fonts
    @State private var hovering = false

    var body: some View {
        let isCurrent = step == model?.step
        let opens = model?.canOpen(step) == true
        Button {
            model?.open(step)
        } label: {
            HStack(spacing: DesignTokens.Space.s10) {
                mark(isCurrent: isCurrent).frame(width: MachineMetrics.icon)
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s4) {
                    Text(step.title)
                        .font(fonts.field)
                        .foregroundStyle(titleColor(isCurrent: isCurrent).color)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if step.isOptional {
                        Text(model?.isSkipped(step) == true && !isCurrent ? "skipped" : "optional")
                            .font(fonts.font(DesignTokens.Text.caption))
                            .foregroundStyle((isFaint ? Theme.Color.textFaint : Theme.Color.textMuted).color)
                            .lineLimit(1)
                    }
                }
                // Filling the row rather than a Spacer, whose gap of the stack `First project optional` needs.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A narrower right edge: `First project optional` needs the room, and nothing stands there.
            .padding(.leading, DesignTokens.Space.s10)
            .padding(.trailing, DesignTokens.Space.s6)
            .frame(height: MachineSetupMetrics.stepHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(fill(isCurrent: isCurrent, opens: opens))
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: opens)
        .disabled(!opens)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private func mark(isCurrent: Bool) -> some View {
        if isCurrent {
            Circle().fill(Theme.Color.accent.color).frame(width: Metrics.dotMedium, height: Metrics.dotMedium)
        } else if model?.isPassed(step) == true {
            MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
        } else if model?.isSkipped(step) == true {
            Circle().strokeBorder(Theme.Color.textFaint.color, lineWidth: MachineSetupMetrics.ringLine)
                .frame(width: MachineSetupMetrics.skippedRing, height: MachineSetupMetrics.skippedRing)
        } else {
            Circle()
                .strokeBorder(
                    (isFaint ? Theme.Color.textFaint : Theme.Color.textMuted).color,
                    lineWidth: MachineSetupMetrics.ringLine
                )
                .frame(width: Metrics.dotSmall, height: Metrics.dotSmall)
        }
    }

    /// Whether the step is out of reach, or the setup is not there yet.
    private var isFaint: Bool { model.map { $0.isLocked(step) } ?? true }

    private func titleColor(isCurrent: Bool) -> RGBA {
        if isCurrent { return Theme.Color.textPrimary }
        return isFaint ? Theme.Color.textFaint : Theme.Color.textBody
    }

    private func fill(isCurrent: Bool, opens: Bool) -> Color {
        if isCurrent { return Theme.Color.surfaceSelected.color }
        return hovering && opens ? Theme.Color.surfaceSelectedInactive.color : .clear
    }
}
