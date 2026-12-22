import AppKit
import DrakkarCore
import SwiftUI

/// The button of Settings, Workspace settings and the machine screens: ``ChromeButton`` drawn in SwiftUI, on its
/// metrics.
///
/// 30 tall with 6-point corners; primary on the accent, danger on red, secondary and destructive in a control border,
/// plain as text; a row as `+ Add file or folder`, as tall as the row it stands in. A button that opens a menu ends in
/// a chevron and fills while its menu is open. An agent's mark in the title is drawn, as in `Ask ✻ claude`.
struct KitButton: View {
    enum Style {
        /// Accent fill, dark semibold text: the one main action.
        case primary
        /// Control border, body text.
        case secondary
        /// Text only, body colour: Cancel.
        case plain
        /// Control border, red text.
        case destructive
        /// Red fill, dark semibold text: an action that deletes.
        case danger
        /// Left-aligned across its width with an icon, accent text: `+ Add file or folder` at the end of a list.
        case row
    }

    enum Size {
        case regular
        /// 24 tall in small text, in a row of a list: no fill under the pointer, the pressed surface while `isOpen`.
        case small
    }

    var title: String
    var style: Style = .secondary
    var size: Size = .regular
    /// An icon before the title, such as the + of `+ Add`.
    var icon: Icon?
    /// Ends the button in a chevron: it opens a menu.
    var opensMenu = false
    /// Fills the button while its menu is open.
    var isOpen = false
    var isEnabled = true
    /// Fills the button in the search-match colour: Settings search found it.
    var highlighted = false
    /// Draws an agent's mark in the title in the agent's colour while enabled, as in `Ask ✻ claude`; for a button
    /// without a fill, where the colour shows.
    var accentsAgentMark = false
    /// Cuts the title in the middle when the button is short of room: a title that names a project.
    var truncates = false
    /// What VoiceOver reads in place of the title.
    var spokenLabel: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(KitButtonFace(button: self))
            .clickablePointer(enabled: isEnabled)
            .disabled(!isEnabled)
            .accessibilityLabel(spokenLabel ?? AgentMark.spoken(title))
    }

    fileprivate var isFilled: Bool { style == .primary || style == .danger }

    fileprivate var padding: CGFloat {
        if size == .small { return DesignTokens.Space.s10 }
        return switch style {
        case .primary: ButtonMetrics.primaryPadding
        case .row: DesignTokens.Space.s10
        default: DesignTokens.Space.s12
        }
    }

    fileprivate var height: CGFloat {
        size == .small ? DesignTokens.Size.s24 : Metrics.dialogButtonHeight
    }

    fileprivate var textStyle: TextStyle {
        if size == .small { return DesignTokens.Text.small }
        if style == .row { return DesignTokens.Text.body }
        return isFilled && isEnabled ? DesignTokens.Text.button : DesignTokens.Text.row
    }

    fileprivate func foreground(hovering: Bool) -> RGBA {
        guard isEnabled else { return isFilled ? Theme.Color.textMuted : Theme.Color.textDisabled }
        switch style {
        case .primary, .danger: return Theme.Color.onAccent
        case .secondary, .plain: return Theme.Color.textBody
        case .destructive: return Theme.Color.statusError
        case .row: return hovering ? Theme.Color.accentTextHover : Theme.Color.accentText
        }
    }

    fileprivate func fill(hovering: Bool, pressing: Bool) -> RGBA? {
        if isFilled, !isEnabled { return Theme.Color.fillDisabled }
        switch style {
        case .primary: return Theme.Color.accent
        case .danger: return Theme.Color.statusError
        case .plain: return pressing ? Theme.Color.surfaceSelected : nil
        case .row: return nil
        case .secondary, .destructive:
            if size == .small { return isOpen ? Theme.Color.surfacePressed : nil }
            if isOpen || (isEnabled && (hovering || pressing)) { return Theme.Color.surfaceSelected }
            return highlighted ? Theme.Color.searchMatch : nil
        }
    }

    fileprivate var hasBorder: Bool { style == .secondary || style == .destructive }
}

/// Draws a ``KitButton``: what it shows, its fill under the pointer and while pressed.
private struct KitButtonFace: ButtonStyle {
    var button: KitButton

    func makeBody(configuration: Configuration) -> some View {
        KitButtonLabel(button: button, pressing: configuration.isPressed)
    }
}

private struct KitButtonLabel: View {
    var button: KitButton
    var pressing: Bool
    @State private var hovering = false
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
        let foreground = button.foreground(hovering: hovering).color
        let isRow = button.style == .row
        HStack(spacing: isRow ? DesignTokens.Space.s10 : DesignTokens.Space.s6) {
            if let icon = button.icon {
                SettingsIcon(icon)
                    .icon(size: ButtonMetrics.labelIcon, color: foreground, lineWidth: icon.strokeWidth)
            }
            title(foreground)
            if button.opensMenu {
                SettingsIcon(.chevronDown)
                    .icon(
                        size: ButtonMetrics.trailingIcon,
                        color: Theme.Color.textMuted.color,
                        lineWidth: Icon.chevronDown.strokeWidth
                    )
            }
        }
        .padding(.horizontal, button.padding)
        .frame(maxWidth: isRow ? .infinity : nil, maxHeight: isRow ? .infinity : nil, alignment: .leading)
        .frame(height: isRow ? nil : button.height)
        .background(shape.fill(button.fill(hovering: hovering, pressing: pressing)?.color ?? .clear))
        .overlay(shape.strokeBorder(button.hasBorder ? Theme.Color.borderControl.color : .clear))
        .contentShape(shape)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private func title(_ color: Color) -> some View {
        let enabled = button.isEnabled && !button.isFilled
        let text = Text.agentMarked(
            button.title,
            font: fonts.nsFont(button.textStyle),
            color: color,
            accentsMarks: button.accentsAgentMark && enabled
        )
        .font(fonts.font(button.textStyle))
        .foregroundStyle(color)
        .lineLimit(1)
        if button.truncates {
            text.truncationMode(.middle)
        } else {
            text.fixedSize()
        }
    }
}

/// The checkbox of Settings and the machine screens: ``Checkbox`` drawn in SwiftUI.
///
/// 14 points with 4-point corners; on — accent with a dark tick; off — only the control border. A box that can't be
/// clicked keeps its tick grey on `fill-disabled` when on and its label in `text-disabled`.
struct KitCheckbox: View {
    var isOn: Bool
    var isEnabled = true
    /// Draws the tick grey while the box still clicks: on, but something over it is off.
    var isHeld = false
    /// The label after the box, 8 points on; `nil` for a box whose row names it.
    var title: String?
    /// Why the box can't be clicked, shown while it can't.
    var offHelp: String?
    var toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s8) {
                KitCheckboxBox(mark: isOn ? .on : .off, isGrey: isHeld || !isEnabled)
                if let title { KitCheckboxTitle(title: title, isEnabled: isEnabled) }
            }
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .help(isEnabled ? "" : offHelp ?? "")
        .accessibilityLabel(title ?? "On")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
    }
}

private struct KitCheckboxTitle: View {
    var title: String
    var isEnabled: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(title)
            .font(fonts.font(DesignTokens.Text.row))
            .foregroundStyle((isEnabled ? Theme.Color.textBody : Theme.Color.textDisabled).color)
            .lineLimit(1)
            .fixedSize()
    }
}

/// The box of a ``KitCheckbox``, for a row that lays out its own label.
struct KitCheckboxBox: View {
    enum Mark {
        case on, off
        /// Some of what the box stands for is on: a dash in place of the tick.
        case mixed
    }

    var mark: Mark
    /// Grey in place of the accent: on, but held or disabled.
    var isGrey = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
        let style = StrokeStyle(lineWidth: ControlMetrics.tickWidth, lineCap: .round, lineJoin: .round)
        let markColor = (isGrey ? Theme.Color.textMuted : Theme.Color.onAccent).color
        ZStack {
            switch mark {
            case .off:
                shape.strokeBorder(Theme.Color.borderControl.color)
            case .on, .mixed:
                shape.fill((isGrey ? Theme.Color.fillDisabled : Theme.Color.accent).color)
                CheckboxMark(isDash: mark == .mixed).stroke(markColor, style: style)
            }
        }
        .frame(width: Metrics.checkboxSize, height: Metrics.checkboxSize)
    }
}

/// The tick of a checked box at the fractions ``Checkbox`` draws it, or the dash of a mixed one: a line through
/// `fractions` of the box, counted from its bottom left.
private struct CheckboxMark: Shape {
    var fractions: [CGPoint]

    init(isDash: Bool) {
        fractions =
            isDash
            ? [ControlMetrics.dashStart, ControlMetrics.dashEnd]
            : [ControlMetrics.tickStart, ControlMetrics.tickCorner, ControlMetrics.tickEnd]
    }

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines(fractions.map { CGPoint(x: rect.minX + rect.width * $0.x, y: rect.maxY - rect.height * $0.y) })
        return path
    }
}

/// A status dot drawn in SwiftUI as ``StatusDotView`` draws it: its ``DotLook``, the halo of a live working dot, and a
/// fade while something runs.
struct StatusDot: View {
    var style: DotStyle
    /// An event the user has not seen: a ring of its colour past a dark gap, outside the dot's frame.
    var unseen: DotStyle?
    var size: CGFloat = Metrics.dotLarge
    /// Draws the halo around a working dot.
    var showsHalo = false
    /// Fades the dot out and in while something runs; still when the user asked for less motion.
    var pulses = false
    @State private var faded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = DotLook(style, unseen: unseen)
        middle(look)
            .frame(width: size, height: size)
            .background {
                if showsHalo, style == .working, look.ring == nil {
                    Circle()
                        .fill(Theme.Color.statusWorkingHalo.color)
                        .padding(-Metrics.haloWidth)
                }
            }
            .overlay {
                if let ring = look.ring {
                    Circle()
                        .strokeBorder(ring.color, lineWidth: Metrics.unseenRingWidth)
                        .padding(-(Metrics.unseenRingGap + Metrics.unseenRingWidth))
                }
            }
            .opacity(faded ? Double(Metrics.pulseOpacity) : 1)
            .onAppear { if pulses { startPulse() } }
            .onChange(of: pulses) { _, now in now ? startPulse() : stopPulse() }
    }

    @ViewBuilder private func middle(_ look: DotLook) -> some View {
        if let color = look.middleColor?.color {
            switch look.middle {
            case .idle: Circle().strokeBorder(color, lineWidth: Metrics.idleRingWidth)
            case .workingRing: Circle().strokeBorder(color, lineWidth: size * Metrics.waitingRingShare)
            case .hidden: Color.clear
            default: Circle().fill(color)
            }
        } else {
            Color.clear
        }
    }

    private func startPulse() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: Metrics.pulseHalfPeriod).repeatForever(autoreverses: true)) { faded = true }
    }

    private func stopPulse() {
        withAnimation(nil) { faded = false }
    }
}

/// The × of a tab drawn in SwiftUI (``ChromeButton/Style/tabClose``).
///
/// A 20-point square with a 12-point icon, muted; bright on `surface-pressed` with 4-point corners under the pointer.
/// Its tooltip names what it removes.
struct KitCloseButton: View {
    static let side: CGFloat = StripMetrics.closeButton

    /// The tooltip and what VoiceOver reads.
    var name: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            SettingsIcon(.close)
                .icon(
                    size: StripMetrics.closeIcon,
                    color: (hovering ? Theme.Color.textPrimary : Theme.Color.textMuted).color,
                    lineWidth: Icon.close.strokeWidth
                )
                .frame(width: Self.side, height: Self.side)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                        .fill(hovering ? Theme.Color.surfacePressed.color : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .onHover { hovering = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}

/// The yellow warning bar, as the Inbox's: a `prompt-border` border on `prompt-fill`, 6-point corners, a 14-point
/// icon in `status-waiting`, the words in body text, the link that settles it at the right.
struct KitWarning: View {
    var text: AttributedString
    var icon: Icon = .warning
    /// The link's words, `nil` for none.
    var actionTitle: String?
    var action: () -> Void = {}
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
            SettingsIcon(icon)
                .icon(size: KitWarningMetrics.icon, color: Theme.Color.statusWaiting.color, lineWidth: icon.strokeWidth)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - KitWarningMetrics.iconDrop }
            Text(text)
                .font(fonts.body)
                .foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle {
                SettingsLink(title: actionTitle, font: fonts.body, hovers: true, action: action)
                    .fixedSize()
            }
        }
        .padding(.vertical, DesignTokens.Space.s8)
        .padding(.horizontal, DesignTokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.Color.promptFill.color))
        .overlay(shape.strokeBorder(Theme.Color.promptBorder.color))
    }
}

/// The icon of a ``KitWarning``, and how far under the text's baseline its bottom sits: centred on the first line.
private enum KitWarningMetrics {
    static let icon: CGFloat = 14
    static let iconDrop: CGFloat = 2
}

/// A short reason with what to do in the red box: `status-error` border on `status-error-fill`, 6-point corners, the
/// reason red, what to do in body text under it, the buttons that act on it, if any, under them.
struct ProblemBox<Actions: View>: View {
    var reason: String
    var detail: AttributedString?
    /// A way out at the end of the detail, such as Go up.
    var link: ProblemLink?
    var actionKind: ProblemActionKind = .button
    @ViewBuilder var actions: Actions
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(reason).foregroundStyle(Theme.Color.statusError.color).textSelection(.enabled)
            if let detail {
                Group {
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
                .padding(.top, DesignTokens.Space.s2)
            }
            if Actions.self != EmptyView.self {
                HStack(spacing: DesignTokens.Space.s8) { actions }.padding(.top, actionKind.gap)
            }
        }
        .font(fonts.font(DesignTokens.Text.row))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, DesignTokens.Space.s8)
        .padding(.horizontal, DesignTokens.Space.s10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.statusErrorFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.statusError.color))
    }

    private func detailText(_ detail: AttributedString) -> some View {
        Text(detail).foregroundStyle(Theme.Color.textBody.color)
    }

    private func linkButton(_ link: ProblemLink) -> some View {
        SettingsLink(title: link.title, font: fonts.font(DesignTokens.Text.row), hovers: true, action: link.action)
    }
}

extension ProblemBox {
    init(
        reason: String,
        detail: String?,
        link: ProblemLink? = nil,
        actionKind: ProblemActionKind = .button,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            reason: reason,
            detail: detail.map { AttributedString($0) },
            link: link,
            actionKind: actionKind,
            actions: actions
        )
    }
}

extension ProblemBox where Actions == EmptyView {
    init(reason: String, detail: String? = nil, link: ProblemLink? = nil) {
        self.init(reason: reason, detail: detail, link: link) { EmptyView() }
    }

    init(reason: String, detail: AttributedString?) {
        self.init(reason: reason, detail: detail, link: nil) { EmptyView() }
    }
}

/// What stands under the text of a ``ProblemBox``: a link sits closer to it than a button.
enum ProblemActionKind {
    case button
    case link

    var gap: Double {
        switch self {
        case .button: DesignTokens.Space.s6
        case .link: DesignTokens.Space.s4
        }
    }
}

/// A link at the end of the detail of a ``ProblemBox``.
struct ProblemLink {
    var title: String
    var action: () -> Void
}

/// A reason with what a program printed, as ``GitErrorView`` shows it: a red line on the plain background, what to do
/// under it, the output in a dark mono box with Copy in its top right corner, then the buttons that act on it.
struct ProblemOutput<Actions: View>: View {
    var reason: String
    var fix: String
    var output: String
    /// Who printed the output, as Copy's tooltip names it.
    var program: String
    @ViewBuilder var actions: Actions
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(reason).foregroundStyle(Theme.Color.statusError.color).textSelection(.enabled)
            if !fix.isEmpty {
                Text(fix).foregroundStyle(Theme.Color.textBody.color).padding(.top, GitErrorMetrics.fixGap)
            }
            OutputBlock(output: output, program: program).padding(.top, GitErrorMetrics.boxGap)
            if Actions.self != EmptyView.self {
                HStack(spacing: DesignTokens.Space.s8) { actions }.padding(.top, DesignTokens.Space.s6)
            }
        }
        .font(fonts.small)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a program printed, as ``GitErrorView`` boxes it: mono lines that end in … rather than wrap, Copy in the top
/// right corner, and the first lines with `N more lines  Show all` under them until Show all.
private struct OutputBlock: View {
    var output: String
    var program: String
    @State private var showsAll = false
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let isFolded = !showsAll && lines.count > GitErrorMetrics.foldedLines
        let padding = GitErrorMetrics.boxPadding
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(
                Array(lines.prefix(isFolded ? GitErrorMetrics.foldedLines : lines.count).enumerated()),
                id: \.offset
            ) {
                Text($0.element)
                    .font(fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textTerminal.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: GitErrorMetrics.line)
            }
            if isFolded {
                HStack(spacing: GitErrorMetrics.moreGap) {
                    Text("\(lines.count - GitErrorMetrics.foldedLines) more lines").foregroundStyle(
                        Theme.Color.textMuted.color
                    )
                    SettingsLink(title: "Show all", font: fonts.small) { showsAll = true }
                }
                .font(fonts.small)
                .frame(height: GitErrorMetrics.footerRow)
                .padding(.top, GitErrorMetrics.footerGap + GitErrorMetrics.footerRowTop)
            }
        }
        .textSelection(.enabled)
        .padding(.top, padding.top)
        .padding(.leading, padding.left)
        .padding(.bottom, padding.bottom)
        .padding(.trailing, padding.right + GitErrorMetrics.copyClearance)
        .frame(
            maxWidth: .infinity,
            minHeight: GitErrorMetrics.copyTop * 2 + GitErrorMetrics.copyHeight,
            alignment: .topLeading
        )
        .overlay(alignment: .topTrailing) {
            CopyLink(text: output, font: fonts.small)
                .help("Copy all of \(program)'s output")
                .padding(.horizontal, GitErrorMetrics.copyPadding)
                .frame(height: GitErrorMetrics.copyHeight)
                .padding(.top, GitErrorMetrics.copyTop)
                .padding(.trailing, GitErrorMetrics.copyRight)
        }
        .background(shape.fill(Theme.Color.surfaceTerminal.color))
        .overlay(shape.strokeBorder(Theme.Color.borderDivider.color))
    }
}

/// The empty state of Settings and the machine screens: ``EmptyStateView`` drawn in SwiftUI, on its metrics.
///
/// Grey icon 40, title, muted text in a column, the buttons 18 apart with the main one last, on the right; all in the
/// middle of the area.
struct KitEmptyState<Actions: View>: View {
    var icon: Icon?
    var iconLineWidth = Metrics.iconStroke
    var title: String
    var message: String?
    /// The widest the text column gets.
    var messageWidth = EmptyStateMetrics.contentWidth
    @ViewBuilder var actions: Actions
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(spacing: 0) {
            if let icon {
                SettingsIcon(icon)
                    .icon(
                        size: EmptyStateMetrics.icon,
                        color: Theme.Color.borderControl.color,
                        lineWidth: iconLineWidth
                    )
                    .padding(.bottom, EmptyStateMetrics.iconGap)
            }
            Text(title)
                .font(fonts.title)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(fonts.body)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: messageWidth)
                    .padding(.top, EmptyStateMetrics.textGap)
            }
            if Actions.self != EmptyView.self {
                HStack(spacing: EmptyStateMetrics.actionGap) { actions }.padding(.top, EmptyStateMetrics.textGap)
            }
        }
        .padding(DesignTokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension KitEmptyState where Actions == EmptyView {
    init(icon: Icon? = nil, title: String, message: String?, messageWidth: CGFloat = EmptyStateMetrics.contentWidth) {
        self.init(icon: icon, title: title, message: message, messageWidth: messageWidth) { EmptyView() }
    }
}

/// One choice of a ``KitSegmented`` control.
struct SettingsSegment: Identifiable {
    var id: String
    var label: String
    var mark: String?
    var markColor: RGBA = Theme.Color.textMuted
    /// False greys the label out and ignores clicks, such as Hand to a role in a flow without roles.
    var isEnabled = true
    /// What the choice means, shown on hover.
    var hint: String?
    /// A number in mono after the label, such as the tools turned on.
    var count: String?
    /// A small dot after the label and its number, such as for a warning inside.
    var dot: RGBA?
}

/// The segmented control of Settings and Workspace settings: ``SegmentedControl`` drawn in SwiftUI.
///
/// Small, 26 tall, by default: the chosen segment `surface-pressed` in a `surface-terminal` track with a
/// `border-divider` border, labels as large as the Settings fields'. A row's (`copy | sync`) is the control's own
/// size 18 with its labels. One not chosen lights quietly under the pointer. A choice that can't be picked is grey and still says on hover why.
struct KitSegmented: View {
    var options: [SettingsSegment]
    var selected: String
    var size: SegmentedControl.Size = .small
    var pick: (String) -> Void
    @State private var hoveredOption: String?
    @Environment(\.settingsFonts) private var fonts

    /// Settings' small segments take the fields' labels and padding; every other size keeps its own.
    private var label: TextStyle { size == .small ? KitSegmentedMetrics.label : size.textStyle }
    private var padding: CGFloat { size == .small ? KitSegmentedMetrics.padding : size.segmentPadding }

    var body: some View {
        let size = size
        HStack(spacing: size.gap) {
            ForEach(options) { option in
                let isOn = option.id == selected
                let isLit = option.isEnabled && option.id == hoveredOption
                Button {
                    if option.isEnabled { pick(option.id) }
                } label: {
                    HStack(spacing: DesignTokens.Space.s6) {
                        if let mark = option.mark {
                            Text(mark).foregroundStyle(option.markColor.color)
                        }
                        // A segment is as wide as its label: cut off, the choices cannot be told apart.
                        Text(option.label)
                            .foregroundStyle(
                                (option.isEnabled
                                    ? (isOn || isLit ? Theme.Color.textPrimary : size.unchosenText)
                                    : Theme.Color.textDisabled)
                                    .color
                            )
                            .fixedSize()
                        if let count = option.count {
                            Text(count).font(fonts.monoSmall).foregroundStyle(
                                (isOn ? Theme.Color.textPrimary : Theme.Color.textBody).color
                            )
                        }
                        if let dot = option.dot {
                            Circle().fill(dot.color).frame(
                                width: KitSegmentedMetrics.dot,
                                height: KitSegmentedMetrics.dot
                            )
                        }
                    }
                    .font(fonts.font(label))
                    .padding(.horizontal, padding)
                    .frame(height: size.segmentHeight)
                    .background(
                        RoundedRectangle(cornerRadius: size.segmentRadius)
                            .fill(isOn ? Theme.Color.surfacePressed.color : isLit ? size.hoverFill.color : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .onHover { inside in
                    if inside { hoveredOption = option.id } else if isLit { hoveredOption = nil }
                }
                // Not `.disabled`: a grey choice still says on hover why it is.
                .settingsButtonStyle(enabled: option.isEnabled)
                .help(option.hint ?? "")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(size.edge)
        .background(RoundedRectangle(cornerRadius: size.radius).fill(size.track?.color ?? .clear))
        .overlay(RoundedRectangle(cornerRadius: size.radius).strokeBorder(size.border.color))
    }
}

/// What Settings' segments have of their own: labels in row text as its fields, `padding: 0 10px`, a warning dot 6.
private enum KitSegmentedMetrics {
    static let label = DesignTokens.Text.row
    static let padding: CGFloat = DesignTokens.Space.s10
    static let dot: CGFloat = 6
}

/// The ✓ of the current item, the same in every menu and list of Settings and Workspace settings;
/// off, it keeps its room so the labels stay in one column.
struct SettingsTick: View {
    var isOn: Bool
    @Environment(\.settingsFonts) private var fonts

    // VoiceOver hears the row selected instead: an invisible ✓ would name every row.
    var body: some View {
        Text("✓").font(fonts.font(DesignTokens.Text.caption)).foregroundStyle(
            isOn ? Theme.Color.textBody.color : .clear
        )
        .accessibilityHidden(true)
    }
}
