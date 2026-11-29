import AppKit
import DrakkarCore
import DrakkarModel
import SwiftUI

/// A muted note of the setup's steps and cards, with the `code` spans of ``MachineText``.
struct SetupNote: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        MachineText.rich(text, fonts: fonts)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What fixes a requirement the server lacks: why it matters, its command, then Fix on server…, the sudo password, the
/// run, or what it did.
///
/// Requirements of the setup and the card Fix on <server> show it.
struct SetupFixBlock: View {
    @Bindable var model: MachineSetupModel
    var requirement: ServerRequirement
    /// Whether the password's prompt has its own Cancel: the card's Esc cancels it there.
    var cancels = true
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var typing: Bool

    var body: some View {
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
            state
        }
    }

    @ViewBuilder private var state: some View {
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
                        .focused($typing)
                        .onSubmit { model.runFix(requirement.kind) }
                        .padding(.horizontal, DesignTokens.Space.s10)
                        .frame(height: MachineMetrics.smallFieldHeight)
                        .modifier(SettingsFieldBackground(focused: typing))
                    if cancels {
                        MachineButton(title: "Cancel", kind: .plain, small: true) { model.cancelFix(requirement.kind) }
                    }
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
                Text(doneWords).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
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
    private var doneWords: String {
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
}

/// The ways Claude agents on the server sign in, the account's page, the field of the code, token or key, and why the
/// last sign-in did not take.
///
/// Claude sign-in of the setup and its own card show it.
struct SetupSignInWays: View {
    @Bindable var model: MachineSetupModel
    /// Whether Sign in stands beside the field, as in the card, rather than in the footer.
    var signsInBeside = false
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var typing: Bool

    var body: some View {
        ForEach(ClaudeSignInMethod.allCases, id: \.self) { method in option(method) }
        secretInput
        if let failure = model.signInFailure {
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                Text("Couldn't sign in").font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
                CommandBox(text: failure)
            }
        }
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
        .clickablePointer()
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
                SetupNote("Run `claude setup-token` on this Mac, sign in, copy the token.")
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
            .focused($typing)
            .onSubmit { model.confirm() }
            .disabled(model.signingIn)
            .id(model.secretFieldID)
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(height: DesignTokens.Size.field)
            .modifier(SettingsFieldBackground(focused: typing))
            if signsInBeside {
                MachineButton(
                    title: model.signingIn ? "Signing in…" : "Sign in",
                    isEnabled: !model.signingIn && !model.signInSecret.trimmingCharacters(in: .whitespaces).isEmpty,
                    small: true
                ) { model.signInNow() }
            }
        }
    }
}

/// The server's key with Copy, and the hostings of the user's projects with Check access.
///
/// Git access of the setup and its own card show it.
struct SetupGitKey: View {
    var model: MachineSetupModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        // The name over the key's block, which takes the whole width: beside it, the name would float at the block's
        // top edge, above the key's first line.
        VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
            HStack(spacing: DesignTokens.Space.s6) {
                MachineIcon(icon: .key)
                Text("Key for this server").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
            CommandBox(text: model.serverKey)
        }
        SetupNote(
            "Drakkar made it on the server; one key for every git hosting. Add it to your account there, or "
                + "as a deploy key of a repository."
        )
        if model.hostings.isEmpty {
            SetupNote("No project on this Mac has an origin yet: add the key where your repositories live.")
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
            SetupNote(
                "The hostings of your projects' origins, the repositories in a folder of several too. Check access "
                    + "runs `git ls-remote` on the server against one of their origins; github.com, gitlab.com "
                    + "and bitbucket.org that refuse it still say whether they know the key. A hosting without "
                    + "access only blocks putting its projects on the server."
            )
        }
    }

    private func hostingRow(_ hosting: GitHosting) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            hostingLine(hosting)
            // Why git refused, under the row at its whole width: in the row's column it would break into a narrow
            // tower.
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
}
