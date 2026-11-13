import AppKit
import DrakkarCore
import DrakkarModel
import SwiftUI

/// Sizes of the server setup: a 780-wide card, the step list 180 wide with 30-point rows, the body at least 440
/// tall, requirement rows 30 tall, sign-in options `padding: 8px 10px`, git hostings in a 160-point column.
enum MachineSetupMetrics {
    static let width = Scale.length(780)
    static let listWidth = Scale.length(180)
    static let stepHeight = Scale.length(30)
    static let bodyMinHeight = Scale.length(440)
    static let rowHeight = Scale.length(30)
    static let optionInsets = EdgeInsets(
        top: Scale.length(8),
        leading: Scale.length(10),
        bottom: Scale.length(8),
        trailing: Scale.length(10)
    )
    /// The tallest the projects of First project stand before they scroll: with the rest of the step, the body's
    /// least height.
    static let projectsMaxHeight = Scale.length(280)
    static let hostingWidth = Scale.length(196)
    static let hostingRowHeight = Scale.length(48)
    static let pageWidth = Scale.length(100)
    static let accessWidth = Scale.length(180)
    static let fieldLabelWidth = Scale.length(48)
    static let progressHeight: CGFloat = 4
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
        case sudoPassword, secret, commitName, commitEmail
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
            ForEach(model.unmet) { requirement in fixBlock(requirement) }
            if !model.unmet.isEmpty {
                HStack(spacing: 0) {
                    Text("Or run the commands yourself, then ").font(fonts.field)
                        .foregroundStyle(Theme.Color.textMuted.color)
                    SettingsLink(title: "Check again", font: fonts.field) { model.checkAgain() }
                    Text(".").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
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

    @ViewBuilder
    private func fixBlock(_ requirement: ServerRequirement) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            if let why = requirement.why {
                MachineText.spans(
                    [
                        .init(text: why.lead, color: Theme.Color.textBody, font: fonts.field.weight(.semibold)),
                        .init(text: " " + why.text, color: Theme.Color.textMuted),
                    ],
                    font: fonts.field
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            if let command = requirement.command { CommandBox(text: command) }
            fixState(requirement)
        }
    }

    @ViewBuilder
    private func fixState(_ requirement: ServerRequirement) -> some View {
        switch requirement.fix {
        case .none:
            if requirement.verdict != .met {
                MachineButton(title: "Fix on server…", small: true) { model.askToFix(requirement.kind) }
            }
        case .password:
            VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                Text("[sudo] password for \(sudoUser):")
                    .font(fonts.mono).foregroundStyle(Theme.Color.textBody.color)
                HStack(spacing: DesignTokens.Space.s8) {
                    SecureField("", text: $model.sudoPassword)
                        .textFieldStyle(.plain)
                        .font(fonts.mono)
                        .focused($focus, equals: .sudoPassword)
                        .onSubmit { model.runFix(requirement.kind) }
                        .padding(.horizontal, DesignTokens.Space.s10)
                        .frame(height: MachineMetrics.smallFieldHeight)
                        .modifier(SettingsFieldBackground(focused: focus == .sudoPassword))
                    MachineButton(title: "Cancel", kind: .plain, small: true) { model.cancelFix(requirement.kind) }
                    MachineButton(title: "Run", kind: .primary, isEnabled: !model.sudoPassword.isEmpty, small: true) {
                        model.runFix(requirement.kind)
                    }
                }
                Text("Asked once, for this command. Drakkar passes it to sudo and doesn't keep it.")
                    .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            }
        case .running:
            HStack(spacing: DesignTokens.Space.s8) {
                Spinner()
                Text("Running it on the server…").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
        case .fixed:
            HStack(spacing: DesignTokens.Space.s8) {
                MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                Text(doneWords(requirement)).font(fonts.field)
                    .foregroundStyle(Theme.Color.textBody.color)
            }
        case .failed(let output):
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                Text(requirement.kind == .linger ? "Couldn't turn linger on" : "Couldn't fix it").font(fonts.field)
                    .foregroundStyle(Theme.Color.statusError.color)
                CommandBox(text: output)
                MachineButton(title: "Try again…", small: true) { model.askToFix(requirement.kind) }
            }
        }
    }

    /// What a fix did, once done: `Done: linger is on for deploy.`, `Done: the sandbox starts on dev-4.`.
    private func doneWords(_ requirement: ServerRequirement) -> String {
        switch requirement.kind {
        case .linger: "Done: linger is on for \(sudoUser)."
        case .sandbox: "Done: the sandbox starts on the server."
        default: "Done: \(requirement.title.lowercased())."
        }
    }

    /// The server's user, as sudo asks for its password: `deploy` of `deploy@dev-4.example.net · …`.
    private var sudoUser: String {
        model.subtitle.split(separator: "@").first.map(String.init) ?? "you"
    }

    // MARK: - Install

    private var install: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            VStack(spacing: 0) {
                ForEach(model.installItems) { item in installRow(item) }
            }
            note(
                "Everything goes to `\(model.hostFolder)`. Your own claude on the server, if any, stays as it is: "
                    + "Drakkar's agents use their own copy and config, and Drakkar updates them."
            )
            note(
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
            note("Drakkar checked `claude auth status` in its Claude config on the server.")
        }
        if model.choosesSignIn {
            Text(model.signedIn == nil ? "How Claude agents on the server sign in" : "Sign in another way")
                .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            ForEach(ClaudeSignInMethod.allCases, id: \.self) { method in option(method) }
            secretInput
            if let failure = model.signInFailure {
                VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                    Text("Couldn't sign in").font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
                    CommandBox(text: failure)
                }
            }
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

    private func option(_ method: ClaudeSignInMethod) -> some View {
        let isOn = model.method == method
        return HStack(alignment: .top, spacing: DesignTokens.Space.s10) {
            ZStack {
                Circle().strokeBorder((isOn ? Theme.Color.accent : Theme.Color.borderControl).color)
                if isOn {
                    Circle().fill(Theme.Color.accent.color)
                        .frame(width: MachineSetupMetrics.radioDot, height: MachineSetupMetrics.radioDot)
                }
            }
            .frame(width: MachineSetupMetrics.radio, height: MachineSetupMetrics.radio)
            .padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(method.title).font(fonts.field).fontWeight(.semibold)
                        .foregroundStyle((isOn ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    if method == .account {
                        Text("recommended").font(fonts.font(DesignTokens.Text.caption)).foregroundStyle(
                            Theme.Color.textMuted.color
                        )
                    }
                }
                Text(method.note).font(fonts.small)
                    .foregroundStyle((isOn ? Theme.Color.textBody : Theme.Color.textMuted).color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(MachineSetupMetrics.optionInsets)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(
                isOn ? Theme.Color.surfaceSelected.color : .clear
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((isOn ? Theme.Color.accent : Theme.Color.borderControl).color)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.method = method
            model.signInSecret = ""
        }
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var secretInput: some View {
        switch model.method {
        case .account:
            if let url = model.signInURL {
                HStack(spacing: DesignTokens.Space.s12) {
                    Text(url).font(fonts.monoSmall).foregroundStyle(Theme.Color.textTerminal.color)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    SettingsLink(title: "Open") {
                        if let link = URL(string: url) { NSWorkspace.shared.open(link) }
                    }
                    CopyLink(text: url)
                }
                .padding(MachineMetrics.commandInsets)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color)
                )
            }
            secretField(label: "Code", prompt: "Paste the code claude.ai shows", secure: false)
        case .token:
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
                note("Run `claude setup-token` on this Mac, sign in, copy the token.")
                SettingsLink(title: "Open in a tab", font: fonts.small) { model.onOpenInTab?("claude setup-token") }
                    .fixedSize()
            }
            secretField(label: "Token", prompt: "sk-ant-oat01-…", secure: true)
        case .apiKey:
            secretField(label: "Key", prompt: "sk-ant-api03-…", secure: true)
        }
    }

    private func secretField(label: String, prompt: String, secure: Bool) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: MachineSetupMetrics.fieldLabelWidth, alignment: .leading)
            Group {
                if secure {
                    SecureField("", text: $model.signInSecret, prompt: Text(prompt))
                } else {
                    TextField("", text: $model.signInSecret, prompt: Text(prompt))
                }
            }
            .textFieldStyle(.plain)
            .font(fonts.mono)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($focus, equals: .secret)
            .onSubmit { model.confirm() }
            .id(model.secretFieldID)
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(height: DesignTokens.Size.field)
            .modifier(SettingsFieldBackground(focused: focus == .secret))
        }
    }

    // MARK: - Git

    private var git: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            Text("How the server reaches origin — once, so its agents push while this Mac sleeps")
                .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            // The name over the key's block, which takes the whole width: beside it the name floated at the block's
            // top edge, above the key's first line.
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                HStack(spacing: DesignTokens.Space.s6) {
                    MachineIcon(icon: .key)
                    Text("Key for this server").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
                CommandBox(text: model.serverKey)
            }
            note(
                "Drakkar made it on the server; one key for every git hosting. Add it to your account there, or "
                    + "as a deploy key of a repository."
            )
            if model.hostings.isEmpty {
                note("No project on this Mac has an origin yet: add the key where your repositories live.")
            } else {
                Text("Add it to").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                VStack(spacing: 0) {
                    ForEach(Array(model.hostings.enumerated()), id: \.element.id) { index, hosting in
                        if index > 0 { Theme.Color.borderDivider.color.frame(height: 1) }
                        hostingRow(hosting)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                        .strokeBorder(Theme.Color.borderDivider.color)
                )
                note(
                    "The hostings of your projects' origins, the repositories in a folder of several too. Check access "
                        + "runs `git ls-remote` on the server against one of their origins; github.com, gitlab.com "
                        + "and bitbucket.org that refuse it still say whether they know the key. A hosting without "
                        + "access only blocks putting its projects on the server."
                )
            }
            Theme.Color.borderDivider.color.frame(height: 1)
            Text("Commits on the server").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            HStack(spacing: DesignTokens.Space.s10) {
                identityField("Name", text: $model.commitName, field: .commitName)
                identityField("Email", text: $model.commitEmail, field: .commitEmail)
            }
            note("From this Mac's git config. Set on the server only where it's empty (`git config --global`).")
        }
    }

    private func hostingRow(_ hosting: GitHosting) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            hostingLine(hosting)
            // Why git refused, under the row at its whole width: in the row's column it broke into a narrow tower.
            if case .denied(let reason) = hosting.access, !reason.isEmpty {
                CommandBox(text: reason)
                    .padding(.horizontal, DesignTokens.Space.s12)
                    .padding(.bottom, DesignTokens.Space.s12)
            }
        }
    }

    private func hostingLine(_ hosting: GitHosting) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            // A long host of one's own, `git.example.com:2222`, takes a second line rather than an ellipsis.
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                Text(hosting.host).font(fonts.mono).foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.count(of: hosting)).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
            }
            .frame(width: MachineSetupMetrics.hostingWidth, alignment: .leading)
            .help(Self.tooltip(of: hosting))
            Group {
                if let page = hosting.keysPage {
                    SettingsLink(title: "SSH keys ↗", font: fonts.field) {
                        if let url = URL(string: page) { NSWorkspace.shared.open(url) }
                    }
                } else {
                    Text("self-hosted").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
            .frame(width: MachineSetupMetrics.pageWidth, alignment: .leading)
            accessText(hosting)
            Spacer(minLength: DesignTokens.Space.s8)
            switch hosting.access {
            case .unchecked:
                MachineButton(title: "Check access", small: true) { model.checkAccess(hosting.host) }
            case .checking:
                Spinner()
            case .fetchAndPush, .keyAccepted:
                // Reached: nothing is left to do on it.
                EmptyView()
            case .denied:
                SettingsLink(title: "Check again", font: fonts.field) { model.checkAccess(hosting.host) }
            }
        }
        .padding(.horizontal, DesignTokens.Space.s12)
        .padding(.vertical, DesignTokens.Space.s8)
        .frame(minHeight: MachineSetupMetrics.hostingRowHeight)
    }

    /// The hosting's tooltip: the whole host, then the projects there.
    static func tooltip(of hosting: GitHosting) -> String {
        ([hosting.host] + hosting.projects).joined(separator: "\n")
    }

    /// How many of the user's projects are on `hosting`: `2 projects`, `no projects`.
    static func count(of hosting: GitHosting) -> String {
        switch hosting.projects.count {
        case 0: "no projects"
        case 1: "1 project"
        case let count: "\(count) projects"
        }
    }

    @ViewBuilder
    private func accessText(_ hosting: GitHosting) -> some View {
        switch hosting.access {
        case .unchecked, .checking:
            EmptyView()
        case .fetchAndPush, .keyAccepted:
            MachineText.spans(
                [
                    .init(text: "✓ ", color: Theme.Color.statusDone),
                    .init(
                        text: hosting.access == .keyAccepted ? "key accepted" : "fetch and push",
                        color: Theme.Color.textMuted
                    ),
                ],
                font: fonts.field
            )
        case .denied:
            MachineText.spans(
                [
                    .init(text: "✕ ", color: Theme.Color.statusWaiting),
                    .init(text: "no access", color: Theme.Color.textMuted),
                ],
                font: fonts.field
            )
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
            // Welcome may list dozens: they scroll inside the card rather than grow it past the window.
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
                    ForEach(model.projects) { choice in projectRow(choice) }
                }
                .chromeScrollers()
            }
            .frame(maxHeight: MachineSetupMetrics.projectsMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
            anotherProject
            note("How it gets there is the next sheet: clone, send from this Mac, or a folder that's there.")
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
                    Text(line.text).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    Spacer(minLength: 0)
                    if line.warns {
                        Text("Settings › Machines").font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                    }
                }
                .frame(height: MachineSetupMetrics.rowHeight)
            }
            note(
                model.placedProject.map { "New workspace in \($0.name) now offers the server as a place to run." }
                    ?? "Add a project from the server's page in Settings › Machines when you need one."
            )
            .padding(.top, DesignTokens.Space.s6)
        }
    }

    private struct SummaryLine {
        var icon: Icon?
        var text: String
        var warns = false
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
        if !model.serverKey.isEmpty {
            lines.append(SummaryLine(icon: .key, text: (["Key for this server"] + access).joined(separator: " · ")))
        }
        if let placed = model.placedProject {
            lines.append(SummaryLine(icon: .folder, text: "\(placed.name) · \(placed.path)"))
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
                MachineButton(title: "Cancel setup", kind: .plain) { model.cancelSetup() }
            }
            if let skip = model.skipTitle {
                MachineButton(title: skip, kind: .plain) { model.skip() }
            }
            if model.hasBack {
                MachineButton(title: "Back", kind: .plain) { model.back() }
            }
            MachineButton(title: model.actionTitle, kind: .primary, isEnabled: model.canConfirm) { model.confirm() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func note(_ text: String) -> some View {
        MachineText.rich(text, fonts: fonts)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The card's title, `Set up server` and the server's address after it, over a divider.
struct SetupCardHeader: View {
    var subtitle: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s10) {
                Text("Set up server").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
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
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            ForEach(SetupStep.listed, id: \.self) { step in
                let isCurrent = step == model?.step
                Button {
                    model?.open(step)
                } label: {
                    HStack(spacing: DesignTokens.Space.s10) {
                        Group {
                            if model?.isPassed(step) == true && !isCurrent {
                                MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                            } else if isCurrent {
                                Circle().fill(Theme.Color.accent.color)
                                    .frame(width: Metrics.dotMedium, height: Metrics.dotMedium)
                            } else {
                                StatusDot(style: .idle, size: Metrics.dotSmall)
                            }
                        }
                        .frame(width: MachineMetrics.icon)
                        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s4) {
                            Text(step.title)
                                .font(fonts.field)
                                .foregroundStyle(titleColor(isCurrent: isCurrent).color)
                                .lineLimit(1)
                                .layoutPriority(1)
                            if step.isOptional {
                                Text("optional")
                                    .font(fonts.font(DesignTokens.Text.caption))
                                    .foregroundStyle(
                                        (model == nil ? Theme.Color.textFaint : Theme.Color.textMuted).color
                                    )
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
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                            .fill(isCurrent ? Theme.Color.surfaceSelected.color : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .settingsButtonStyle(enabled: model?.canOpen(step) == true)
                .disabled(model?.canOpen(step) != true)
            }
        }
        .padding(DesignTokens.Space.s10)
        .frame(width: MachineSetupMetrics.listWidth, alignment: .topLeading)
    }

    private func titleColor(isCurrent: Bool) -> RGBA {
        guard model != nil else { return Theme.Color.textFaint }
        return isCurrent ? Theme.Color.textPrimary : Theme.Color.textBody
    }
}
