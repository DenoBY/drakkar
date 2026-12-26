import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

extension AgentSignedIn {
    func way(of agent: AgentKind) -> String { agent.title(of: method) }
}

/// The agents a server gets, on Requirements: those of this Mac, each with a box, at least one ticked.
struct SetupAgentChoice: View {
    var model: MachineSetupModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Theme.Color.borderDivider.color.frame(height: 1)
        Text("Agents on the server").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            ForEach(model.offeredAgents, id: \.self) { agent in
                CheckLine(title: agent.productName, isOn: model.agents.contains(agent), agent: agent) {
                    model.toggle(agent)
                }
            }
        }
        SetupNote("The ones you have on this Mac. You can add another later on the server's page.")
    }
}

/// The step of an agent's sign-in: the one found with how it was checked, or the ways to sign in, and what syncs.
struct AgentSignInStep: View {
    @Bindable var model: AgentSignInModel
    var proxy: SetupProxy?
    var confirm: () -> Void
    var openInTab: (String) -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if let signedIn = model.signedIn {
            HStack(spacing: DesignTokens.Space.s8) {
                MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                Text("Signed in as \(signedIn.account) · \(signedIn.way(of: model.agent))")
                    .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                Spacer(minLength: 0)
                if model.choosesWay {
                    SettingsLink(title: "Keep this sign-in", font: fonts.field) { model.keep() }
                } else {
                    SettingsLink(title: "Change", font: fonts.field) { model.change() }
                }
            }
            if let command = model.agent.serverSetup?.statusCommand {
                SetupNote("Drakkar checked `\(command)` in its \(model.agent.displayName) config on the server.")
            }
        }
        if model.choosesWay {
            Text(
                model.signedIn == nil
                    ? "How \(model.agent.displayName) agents on the server sign in" : "Sign in another way"
            )
            .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            AgentSignInWays(model: model, proxy: proxy, confirm: confirm, openInTab: openInTab)
        }
        if !model.isRefused {
            CheckLine(
                title: "Sync my \(model.agent.displayName) instructions to the server",
                note: model.instructionsNote,
                isOn: model.syncsInstructions
            ) { model.syncsInstructions.toggle() }
        }
    }
}

/// The card that only signs an agent in, opened from the server's page.
struct AgentSignInCard: View {
    @Bindable var model: AgentSignInModel
    var proxy: SetupProxy?
    var confirm: () -> Void
    var openInTab: (String) -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if let signedIn = model.signedIn {
            HStack(spacing: DesignTokens.Space.s8) {
                Text.agentMark(model.agent, font: fonts.nsFont(DesignTokens.Text.body))
                    .frame(width: MachineMetrics.icon)
                MachineText.spans(
                    [
                        .init(
                            text: "\(signedIn.way(of: model.agent)) · \(signedIn.account)",
                            color: Theme.Color.textPrimary
                        ),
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
        Text(
            model.signedIn == nil ? "How \(model.agent.displayName) agents on the server sign in" : "Sign in again"
        )
        .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
        AgentSignInWays(model: model, proxy: proxy, signsInBeside: true, confirm: confirm, openInTab: openInTab)
    }
}

/// The ways an agent on the server signs in, the account's page or code, the field of what is pasted, and why the last
/// sign-in did not take.
private struct AgentSignInWays: View {
    @Bindable var model: AgentSignInModel
    /// The server's proxy, offered where the agent's maker refused the server.
    var proxy: SetupProxy?
    /// Whether Sign in stands beside the field, as in the card, rather than in the footer.
    var signsInBeside = false
    var confirm: () -> Void
    var openInTab: (String) -> Void
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var typing: Bool

    var body: some View {
        ForEach(model.ways, id: \.method) { way in option(way) }
        switch model.failure {
        case .refusedServer(let title):
            refusal(title)
        case .words(let words):
            input
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                Text("Couldn't sign in").font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
                CommandBox(text: words)
            }
            tryAgainBeside
        case nil:
            input
        }
    }

    private func option(_ way: AgentSignInWay) -> some View {
        let isOn = model.method == way.method
        return HStack(alignment: .top, spacing: DesignTokens.Space.s10) {
            KitRadio(isOn: isOn).padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(way.title).font(fonts.font(DesignTokens.Text.button))
                        .foregroundStyle((isOn ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    if way == model.ways.first {
                        Text("recommended").font(fonts.font(DesignTokens.Text.caption)).foregroundStyle(
                            Theme.Color.textMuted.color
                        )
                    }
                }
                Text(way.note).font(fonts.small)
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
            model.method = way.method
            model.secret = ""
        }
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var input: some View {
        if let paste = model.way?.paste {
            if let page = model.page, model.method == .account { pageLine(page) }
            if let command = paste.command {
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
                    SetupNote("Run `\(command)` on this Mac, sign in, copy the token.")
                    SettingsLink(title: "Open in a tab", font: fonts.small) { openInTab(command) }.fixedSize()
                }
            }
            secretField(paste)
        } else if let code = model.code {
            AgentSignInCodeView(code: code)
        } else if model.failure == nil, model.signedIn == nil || model.choosesWay, !model.signedInNow {
            HStack(spacing: DesignTokens.Space.s8) {
                Spinner()
                Text("Asking \(model.maker) for a code…").font(fonts.field)
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
        }
    }

    private func pageLine(_ page: String) -> some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Text(page).font(fonts.monoSmall).foregroundStyle(Theme.Color.textTerminal.color)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            SettingsLink(title: "Open") { AgentSignInPage.open(page) }
            CopyLink(text: page)
        }
        .padding(MachineMetrics.commandInsets)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color)
        )
    }

    private func secretField(_ paste: AgentSignInWay.Paste) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            Text(paste.label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: MachineSetupMetrics.fieldLabelWidth, alignment: .leading)
            Group {
                if paste.isSecret {
                    SecureField("", text: $model.secret, prompt: Text(paste.prompt))
                } else {
                    TextField("", text: $model.secret, prompt: Text(paste.prompt))
                }
            }
            .textFieldStyle(.plain)
            .font(fonts.mono)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($typing)
            .onSubmit { confirm() }
            .disabled(model.isSigningIn)
            .id(model.secretFieldID)
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(height: DesignTokens.Size.field)
            .modifier(SettingsFieldBackground(focused: typing))
            if signsInBeside, let title = model.actionTitle {
                KitButton(title: title, isEnabled: model.canSignIn) { model.signIn() }
            }
        }
    }

    /// OpenAI's no to the server itself: said plainly, with the server's one proxy right here.
    @ViewBuilder private func refusal(_ title: String) -> some View {
        ProblemBox(
            reason: title,
            detail:
                "It refuses some countries and hosting networks, so the code can't be asked for. Send the server's agents through a proxy, then try again."
        ) { EmptyView() }
        if let proxy { SetupProxyChoice(proxy: proxy, note: proxy.noteAtSignIn, isDivided: false) }
        tryAgainBeside
    }

    @ViewBuilder private var tryAgainBeside: some View {
        if signsInBeside, model.way?.paste == nil, let title = model.actionTitle {
            KitButton(title: title, isEnabled: model.canSignIn) { model.signIn() }
        }
    }
}

/// The code of a sign-in with Copy and open page, and under it the page and the code's time left.
private struct AgentSignInCodeView: View {
    var code: AgentSignInCode
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Text(code.code).font(fonts.font(DesignTokens.Text.monoLargeStrong))
                .tracking(DesignTokens.Text.monoLargeStrong.kern)
                .foregroundStyle(Theme.Color.textTerminal.color)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            KitButton(title: "Copy and open page", style: .secondary) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code.code, forType: .string)
                AgentSignInPage.open(code.page)
            }
        }
        .padding(MachineMetrics.commandInsets)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color)
        )
        HStack(spacing: DesignTokens.Space.s8) {
            Spinner()
            HStack(spacing: 0) {
                Text("Paste it on ")
                SettingsLink(title: code.shownPage, font: fonts.field) { AgentSignInPage.open(code.page) }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(". \(code.expiry(now: context.date))")
                }
            }
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textMuted.color)
        }
    }
}

private enum AgentSignInPage {
    /// Opens the page a server named, only one of the web.
    static func open(_ page: String) {
        guard let url = URL(string: page), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }
}
