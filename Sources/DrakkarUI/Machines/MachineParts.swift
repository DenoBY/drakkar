import AppKit
import DrakkarCore
import SwiftUI

/// Sizes shared by the machine screens: the label's `padding: 0 5px` in a 4-point frame, row buttons 26 tall, the
/// command box with room inside it.
enum MachineMetrics {
    static let labelInset = Scale.length(5)
    static let labelRadius = DesignTokens.Radius.xs
    static let labelDash: [CGFloat] = [2, 2]
    static let icon: CGFloat = 14
    static let smallButtonHeight = Scale.length(26)
    static let smallButtonPadding: CGFloat = DesignTokens.Space.s10
    /// Inside a command or output box: the text and Copy clear of its frame on every side.
    static let commandInsets = EdgeInsets(
        top: DesignTokens.Space.s10,
        leading: DesignTokens.Space.s12,
        bottom: DesignTokens.Space.s10,
        trailing: DesignTokens.Space.s12
    )
    /// Between a command or output box and the text over or under it.
    static let commandGap = DesignTokens.Space.s8
    /// The body of a machine card under its title, as the dialogs' (`padding-top: 14px`).
    static let bodyTop = DialogMetrics.bodyInsets.top
    /// Between the blocks of a machine card: a list, a warning, a check, a field; as New workspace's groups.
    static let blockGap = DesignTokens.Space.s16
    /// Between a caps label and the block it names.
    static let labelGap = DesignTokens.Space.s6
    static let spinner: CGFloat = 12
    static let spinnerLine: CGFloat = 1.5
    /// Between the spinner of a loading line and its words.
    static let loadingGap = DesignTokens.Space.s8
    static let check: CGFloat = 14
    /// A tick or a cross in a status column.
    static let mark: CGFloat = 13
    /// The icon of an empty pane.
    static let emptyIcon: CGFloat = 40
    /// The width of Remove machine.
    static let removeWidth = Scale.length(460)
    /// A field beside the small buttons, a little taller than they are.
    static let smallFieldHeight = Scale.length(30)
    /// A machine's banner above a list: `padding: 8px 10px`, 6 under it.
    static let bannerPadding = NSSize(width: DesignTokens.Space.s10, height: DesignTokens.Space.s8)
    static let bannerGap: CGFloat = DesignTokens.Space.s6
    /// Move to › with a machine and its project's folder.
    static let moveMenuWidth = Scale.length(280)
    /// A Machine filter's menu and the Scratch window's machine menu.
    static let filterMenuWidth = Scale.length(240)
}

extension MachineTone {
    /// The colour of the label's text and frame.
    var color: RGBA {
        switch self {
        case .normal: Theme.Color.textBody
        case .offline: Theme.Color.textFaint
        case .attention: Theme.Color.statusWaiting
        case .error: Theme.Color.statusError
        }
    }

    /// The colour of the frame: the control border, dashed faint offline.
    ///
    /// A yellow or red frame would look heavier than the grey one beside it, so only the name takes the warning's
    /// colour.
    var frameColor: RGBA {
        switch self {
        case .normal, .attention, .error: Theme.Color.borderControl
        case .offline: Theme.Color.textFaint
        }
    }
}

extension MachineHealth {
    /// The dot of the machine in lists: green online, a blue ring while connecting, grey offline, yellow when
    /// something waits for the user, red when its agents do not work; `nil` while updating, which spins.
    var dot: DotStyle? {
        switch self {
        case .online: .done
        case .connecting: .workingRing
        case .offline: .quiet
        case .updating: nil
        case .attention: .waiting
        case .failed: .error
        }
    }

    /// The colour of the status word.
    var wordColor: RGBA {
        switch self {
        case .online: Theme.Color.statusDone
        case .connecting, .updating: Theme.Color.textMuted
        case .offline: Theme.Color.textMuted
        case .attention: Theme.Color.statusWaiting
        case .failed: Theme.Color.statusError
        }
    }
}

/// The machine's name in a mono frame after a name in mixed lists: solid and calm, dashed and faint offline,
/// yellow or red when something is wrong.
struct MachineTag: View {
    var name: String
    var tone: MachineTone
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(name)
            .font(fonts.monoSmall)
            .foregroundStyle(tone.color.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, MachineMetrics.labelInset)
            .overlay(
                RoundedRectangle(cornerRadius: MachineMetrics.labelRadius)
                    .strokeBorder(
                        tone.frameColor.color,
                        style: StrokeStyle(lineWidth: 1, dash: tone == .offline ? MachineMetrics.labelDash : [])
                    )
            )
    }
}

/// A machine's status dot, or a spinner while it updates.
struct MachineDot: View {
    var health: MachineHealth

    var body: some View {
        if let style = health.dot {
            StatusDot(style: style)
        } else {
            Spinner()
        }
    }
}

/// A status dot drawn in SwiftUI: a fill, or a ring.
struct StatusDot: View {
    var style: DotStyle
    var size: CGFloat = Metrics.dotLarge

    var body: some View {
        Group {
            if let fill = style.fill {
                Circle().fill(fill.color)
            } else if style == .workingRing {
                Circle().strokeBorder(Theme.Color.statusWorking.color, lineWidth: 1.5)
            } else if style == .idle {
                Circle().strokeBorder(Theme.Color.statusIdle.color, lineWidth: 1.5)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
    }
}

/// A small turning ring: something runs.
struct Spinner: View {
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.Color.borderControl.color, lineWidth: 1.5)
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(Theme.Color.statusWorking.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .padding(0.75)
                .rotationEffect(.degrees(turning ? 360 : 0))
                // Only the turn animates: a transaction around the start would also move the ring with its line's
                // layout, off the middle of the text.
                .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: turning)
        }
        .frame(width: MachineMetrics.spinner, height: MachineMetrics.spinner)
        .onAppear { turning = true }
    }
}

/// An icon of the app's set at a size and colour.
struct MachineIcon: View {
    var icon: Icon
    var color: RGBA = Theme.Color.textMuted
    var size: CGFloat = MachineMetrics.icon

    var body: some View {
        SettingsIcon(data: icon.pathData).icon(size: size, color: color.color)
    }
}

/// The buttons of the machine cards and panes, as the dialogs draw them.
struct MachineButton: View {
    enum Kind {
        /// Accent fill, the default action.
        case primary
        /// Red fill, an action that deletes.
        case danger
        /// A control-border frame.
        case secondary
        /// Text only, such as Cancel.
        case plain
    }

    var title: String
    var kind: Kind = .secondary
    var isEnabled = true
    var small = false
    var action: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(filled ? fonts.font(DesignTokens.Text.bodyStrong, size: SettingsMetrics.fieldFont) : fonts.field)
                .fontWeight(filled && isEnabled ? .semibold : .regular)
                .foregroundStyle(foreground.color)
                .padding(.horizontal, small ? MachineMetrics.smallButtonPadding : DesignTokens.Space.s12)
                .frame(height: small ? MachineMetrics.smallButtonHeight : Metrics.dialogButtonHeight)
                .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(fill))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .strokeBorder(kind == .secondary ? Theme.Color.borderControl.color : .clear)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
    }

    private var filled: Bool { kind == .primary || kind == .danger }

    private var foreground: RGBA {
        guard isEnabled else { return filled ? Theme.Color.textMuted : Theme.Color.textDisabled }
        return filled ? Theme.Color.onAccent : Theme.Color.textBody
    }

    private var fill: Color {
        switch kind {
        case .primary: (isEnabled ? Theme.Color.accent : Theme.Color.fillDisabled).color
        case .danger: (isEnabled ? Theme.Color.statusError : Theme.Color.fillDisabled).color
        case .secondary, .plain: .clear
        }
    }
}

/// A command or output in the terminal surface, mono, with Copy at the right of its first line.
struct CommandBox: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
            Text(text)
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textTerminal.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyLink(text: text)
        }
        .padding(MachineMetrics.commandInsets)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color)
        )
    }
}

/// A short reason with what to do, in the red box of the dialogs; the buttons that act on it, if any, under them.
struct ProblemBox<Actions: View>: View {
    var reason: String
    var detail: String?
    /// A way out at the end of the detail, such as Go up.
    var link: ProblemLink?
    @ViewBuilder var actions: Actions
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(reason).foregroundStyle(Theme.Color.statusError.color)
            if let detail {
                if let link {
                    // After the detail on its line while it fits, else under it.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s4) {
                            detailText(detail)
                            linkButton(link)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            detailText(detail)
                            linkButton(link)
                        }
                    }
                } else {
                    detailText(detail)
                }
            }
            if Actions.self != EmptyView.self {
                HStack(spacing: DesignTokens.Space.s8) { actions }.padding(.top, DesignTokens.Space.s6)
            }
        }
        .font(fonts.field)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, DesignTokens.Space.s8)
        .padding(.horizontal, DesignTokens.Space.s10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.statusErrorFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.statusError.color))
    }

    private func detailText(_ detail: String) -> some View {
        Text(detail).foregroundStyle(Theme.Color.textBody.color)
    }

    private func linkButton(_ link: ProblemLink) -> some View {
        SettingsLink(title: link.title, font: fonts.field, hovers: true, action: link.action)
    }
}

extension ProblemBox where Actions == EmptyView {
    init(reason: String, detail: String? = nil, link: ProblemLink? = nil) {
        self.init(reason: reason, detail: detail, link: link) { EmptyView() }
    }
}

/// A link at the end of the detail of a ``ProblemBox``.
struct ProblemLink {
    var title: String
    var action: () -> Void
}

/// The footer of a machine card: a link on the left, the key hint, the buttons on the right.
struct CardFooter<Leading: View, Buttons: View>: View {
    var hints: [KeyHint]
    @ViewBuilder var leading: Leading
    @ViewBuilder var buttons: Buttons
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            if !hints.isEmpty { KeyHintText(hints, font: fonts.monoSmall) }
            leading
            Spacer(minLength: DesignTokens.Space.s8)
            buttons
        }
        .padding(DialogMetrics.footerPadding)
        .padding(.horizontal, DesignTokens.Space.s16 - DialogMetrics.footerPadding)
    }
}

/// A box that can be ticked, accent when on.
struct MachineCheckbox: View {
    var isOn: Bool
    var isEnabled = true
    var toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                    .fill((isOn ? Theme.Color.accent : Theme.Color.surfaceTerminal).color)
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                    .strokeBorder((isOn ? Theme.Color.accent : Theme.Color.borderControl).color)
                if isOn {
                    SettingsIcon(data: Icon.check.pathData)
                        .icon(size: FlowsSettingsMetrics.checkTick, color: Theme.Color.onAccent.color, lineWidth: 2.4)
                }
            }
            .frame(width: MachineMetrics.check, height: MachineMetrics.check)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
    }
}

/// A ticked line: the box, a title and a note under it, a part of the note in backticks in mono.
struct CheckLine: View {
    var title: String
    var note: String?
    var isOn: Bool
    var isEnabled = true
    var toggle: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s8) {
            MachineCheckbox(isOn: isOn, isEnabled: isEnabled, toggle: toggle)
                .accessibilityLabel(title)
                .padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                MachineText.rich(title, fonts: fonts).foregroundStyle(
                    (isEnabled ? Theme.Color.textBody : Theme.Color.textDisabled).color
                )
                if let note {
                    MachineText.rich(note, fonts: fonts, base: fonts.small, mono: fonts.monoSmall)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .contentShape(Rectangle())
        .clickablePointer(enabled: isEnabled)
        .onTapGesture { if isEnabled { toggle() } }
    }
}
