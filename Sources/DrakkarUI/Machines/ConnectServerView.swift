import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// Sizes of Connect a server: a 600-wide card, the port field 110 wide, host rows 34 tall with the name in a
/// 98-point column, connect steps 28 tall.
enum ConnectServerMetrics {
    static let width = Scale.length(600)
    static let portWidth = Scale.length(110)
    static let hostRowHeight = Scale.length(34)
    static let hostNameWidth = Scale.length(98)
    static let stepHeight: CGFloat = DesignTokens.Size.s28
    static let fieldHeight = DesignTokens.Size.field
}

/// Text with `code` spans in mono, as the notes of the machine screens write paths and commands.
enum MachineText {
    /// A part of a line in its own colour and font.
    struct Span {
        var text: String
        var color: RGBA
        var font: Font?
    }

    /// `text` with each span between backticks in the mono font, `mono` or the field's.
    @MainActor
    static func rich(_ text: String, fonts: SettingsFonts, base: Font? = nil, mono: Font? = nil) -> Text {
        var result = AttributedString()
        for (index, part) in text.split(separator: "`", omittingEmptySubsequences: false).enumerated() {
            var run = AttributedString(String(part))
            run.font = index.isMultiple(of: 2) ? (base ?? fonts.field) : (mono ?? fonts.mono)
            result.append(run)
        }
        return Text(result)
    }

    /// The spans as one text that wraps.
    static func spans(_ spans: [Span], font: Font) -> Text {
        var result = AttributedString()
        for span in spans {
            var run = AttributedString(span.text)
            run.font = span.font ?? font
            run.foregroundColor = span.color.color
            result.append(run)
        }
        return Text(result)
    }
}

/// The Connect a server card.
struct ConnectServerView: View {
    @Bindable var model: ConnectServerModel
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case query, port, name, secret
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title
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
                KitButton(title: "Cancel", style: .plain) { model.cancel() }
                KitButton(title: model.actionTitle, style: .primary, isEnabled: model.canConfirm) {
                    model.confirm()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: ConnectServerMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
        .onAppear { focus = model.reconnecting == nil ? .query : .secret }
        .onChange(of: model.stage) { _, stage in
            switch stage {
            case .question, .noKey(.password): focus = .secret
            default: break
            }
        }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s10) {
            Text("Connect a server").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            if let subtitle = model.subtitle {
                Text(subtitle).font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DesignTokens.Space.s16)
        .frame(height: Metrics.dialogTitleHeight)
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .pick:
            pick
        case .connecting(let step):
            steps(at: step)
            note("Uses `/usr/bin/ssh` with your `~/.ssh/config`, agent and keys.")
        case .hostKey(let type, let fingerprint):
            Text("First connection to \(model.target?.host ?? "")")
                .font(fonts.font(DesignTokens.Text.rowStrong)).foregroundStyle(Theme.Color.textPrimary.color)
            CommandBox(text: "\(type) key fingerprint is \(fingerprint)")
            note("Compare it with the one your hosting shows for the server. Trusting adds it to `~/.ssh/known_hosts`.")
        case .question(let prompt) where model.reconnecting != nil:
            // A server of the list: its one step stays over the question.
            steps(at: .ssh)
            if let refusal = model.questionRefusal {
                Text(refusal).font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
            }
            secretField(label: prompt)
            note(model.questionNote)
        case .question(let prompt):
            secretField(label: prompt)
            note(
                "ssh asks for it. Drakkar passes it to ssh once and doesn't keep it. Same field for a password or a key passphrase."
            )
        case .noKey(let stage):
            noKey(stage)
        case .unreachable(let output):
            ProblemBox(
                reason: "Couldn't reach \(model.target.map { "\($0.host):\($0.port)" } ?? "the server")",
                detail: "\(output) Check the address, the VPN, or ProxyJump in ~/.ssh/config."
            )
        case .notLinux(let system):
            ProblemBox(
                reason: "\(model.target?.name ?? "The server") runs \(system)",
                detail: "Drakkar servers are Linux only for now: x86_64 or aarch64."
            )
        }
    }

    // MARK: - Picking

    private var pick: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            HStack(spacing: DesignTokens.Space.s8) {
                HStack(spacing: DesignTokens.Space.s8) {
                    MachineIcon(icon: .search)
                    TextField(
                        "",
                        text: $model.query,
                        prompt: Text(model.hosts.isEmpty ? "Host from ~/.ssh/config, or user@host" : "dev or user@host")
                            .foregroundStyle(Theme.Color.textFaint.color)
                    )
                    .textFieldStyle(.plain)
                    .literalText()
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .focused($focus, equals: .query)
                    .onChange(of: model.query) { _, _ in model.queryChanged() }
                    .onSubmit { model.confirm() }
                    .onKeyPress(.downArrow) {
                        model.move(by: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        model.move(by: -1)
                        return .handled
                    }
                }
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: ConnectServerMetrics.fieldHeight)
                .modifier(SettingsFieldBackground(focused: focus == .query))
                HStack(spacing: DesignTokens.Space.s8) {
                    Text("Port").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                    TextField("", text: $model.port)
                        .textFieldStyle(.plain)
                        .literalText()
                        .font(fonts.mono)
                        .foregroundStyle(Theme.Color.textPrimary.color)
                        .focused($focus, equals: .port)
                }
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(width: ConnectServerMetrics.portWidth, height: ConnectServerMetrics.fieldHeight)
                .modifier(SettingsFieldBackground(focused: focus == .port))
            }
            if model.hosts.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                    Text("No hosts in ~/.ssh/config").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    note(
                        "Type `user@host`. To use a short name, a key or a jump host, add a Host block to `~/.ssh/config` "
                            + "— Drakkar connects with your system ssh and reads it."
                    )
                }
            } else {
                hostList
            }
            nameField
        }
    }

    /// The server's name in the list: the `Host` picked or the typed host's, which the user may type over.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            HStack(spacing: DesignTokens.Space.s8) {
                Text("Name").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                TextField(
                    "",
                    text: $model.nameField,
                    prompt: Text(model.suggestedName).foregroundStyle(Theme.Color.textFaint.color)
                )
                .textFieldStyle(.plain)
                .literalText()
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .focused($focus, equals: .name)
                .onSubmit { model.confirm() }
                .accessibilityLabel("Name")
            }
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(height: ConnectServerMetrics.fieldHeight)
            .modifier(SettingsFieldBackground(focused: focus == .name))
            if let problem = model.nameProblem {
                Text(problem).font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
            }
        }
    }

    private var hostList: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            HStack {
                Text("SSH HOSTS").font(fonts.caps).tracking(DesignTokens.Text.labelCaps.kern)
                    .foregroundStyle(Theme.Color.textMuted.color)
                Spacer()
                Text(model.configPath).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
            VStack(spacing: DesignTokens.Space.s2) {
                ForEach(model.matches) { host in hostRow(host) }
            }
            .padding(DesignTokens.Space.s4)
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color)
            )
            if let added = model.addedMatch {
                Text("Matches by name and address. \(added.name) is added already: it's in Settings › Machines.")
                    .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            } else {
                Text("Matches by name and address.").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            }
        }
    }

    private func hostRow(_ host: SSHHostChoice) -> some View {
        let isOn = host.name == model.highlighted
        let color = host.isAdded ? Theme.Color.textFaint : (isOn ? Theme.Color.textPrimary : Theme.Color.textBody)
        return HStack(spacing: DesignTokens.Space.s10) {
            MachineIcon(icon: .server, color: host.isAdded ? Theme.Color.textFaint : Theme.Color.textMuted)
            Text(host.name).font(fonts.font(isOn ? DesignTokens.Text.rowStrong : DesignTokens.Text.row))
                .foregroundStyle(color.color)
                .frame(width: ConnectServerMetrics.hostNameWidth, alignment: .leading)
            Text(host.address + (host.jump.map { " via \($0)" } ?? ""))
                .font(fonts.mono)
                .foregroundStyle((host.isAdded ? Theme.Color.textFaint : Theme.Color.textBody).color)
                .lineLimit(1)
            Spacer(minLength: 0)
            if host.isAdded {
                Text("added").font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
        }
        .padding(.horizontal, DesignTokens.Space.s10)
        .frame(height: ConnectServerMetrics.hostRowHeight)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isOn ? Theme.Color.surfaceSelected.color : .clear)
        )
        .contentShape(Rectangle())
        .clickablePointer(enabled: !host.isAdded)
        .onTapGesture(count: 2) { model.pick(host) }
        .onTapGesture { if !host.isAdded { model.highlighted = host.name } }
    }

    // MARK: - Connecting

    private func steps(at current: ConnectStep) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            ForEach(model.shownSteps, id: \.self) { step in
                HStack(spacing: DesignTokens.Space.s10) {
                    Group {
                        if step.rawValue < current.rawValue {
                            MachineIcon(icon: .check, color: Theme.Color.statusDone)
                        } else if step == current {
                            Spinner()
                        } else {
                            StatusDot(style: .idle, size: Metrics.dotMedium)
                        }
                    }
                    .frame(width: MachineMetrics.icon)
                    Text(step.title).font(fonts.field).foregroundStyle(
                        (step.rawValue > current.rawValue ? Theme.Color.textMuted : Theme.Color.textBody).color
                    )
                    Spacer(minLength: 0)
                    if step == .ssh, let detail = model.sshDetail {
                        Text(detail).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                    }
                }
                .frame(height: ConnectServerMetrics.stepHeight)
            }
        }
    }

    // MARK: - Questions

    private func secretField(label: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            Text(label).font(fonts.mono).foregroundStyle(Theme.Color.textBody.color)
            SecureField("", text: $model.secret)
                .textFieldStyle(.plain)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .focused($focus, equals: .secret)
                .onSubmit { model.confirm() }
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: ConnectServerMetrics.fieldHeight)
                .modifier(SettingsFieldBackground(focused: focus == .secret))
        }
    }

    @ViewBuilder
    private func noKey(_ stage: ConnectServerModel.KeyStage) -> some View {
        let name = model.target?.name ?? "the server"
        switch stage {
        case .offered(let shows):
            Text("Permission denied (publickey): \(name) doesn't know a key of this Mac.")
                .font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
            note(
                "Drakkar can add your key to the server: it asks the server's password once and puts "
                    + "`\(model.publicKey)` into `~/.ssh/authorized_keys` on \(name)."
            )
            HStack(spacing: DesignTokens.Space.s16) {
                SettingsLink(title: "Use another key file…", font: fonts.field) { model.useAnotherKey() }
                SettingsLink(title: shows ? "Hide commands" : "Show commands", font: fonts.field) {
                    model.toggleCommands()
                }
            }
            if shows {
                note("The same by hand, in Terminal:")
                CommandBox(text: model.copyIDCommand)
                note("Or point ssh at another key in `~/.ssh/config`:")
                CommandBox(text: model.configBlock)
            }
        case .password:
            Text("Permission denied (publickey): \(name) doesn't know a key of this Mac.")
                .font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
            secretField(label: "\(model.target?.address ?? "")'s password:")
            if let failure = model.keyFailure {
                VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                    Text("Couldn't add the key").font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
                    CommandBox(text: failure)
                }
            }
            note("Asked once, to add the key. Drakkar passes it to ssh and doesn't keep it.")
        case .missing:
            Text("Permission denied (publickey): \(name) doesn't know a key of this Mac.")
                .font(fonts.field).foregroundStyle(Theme.Color.statusError.color)
            note("This Mac has no `\(model.publicKey)` to add. Make one in Terminal, then Retry:")
            CommandBox(text: model.keygenCommand)
            SettingsLink(title: "Use another key file…", font: fonts.field) { model.useAnotherKey() }
        case .added:
            HStack(spacing: DesignTokens.Space.s8) {
                MachineIcon(icon: .check, color: Theme.Color.statusDone)
                Text("This Mac's key is on \(name)").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                Spacer(minLength: 0)
                Text(model.publicKey).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
        }
    }

    private func note(_ text: String) -> some View {
        MachineText.rich(text, fonts: fonts)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
