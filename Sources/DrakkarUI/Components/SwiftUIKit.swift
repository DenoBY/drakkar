import AppKit
import DrakkarCore
import SwiftUI

/// The button of Settings and the machine screens: ``ChromeButton`` drawn in SwiftUI, on its metrics.
///
/// 30 tall with 6-point corners; primary on the accent, danger on red, secondary and destructive in a control border,
/// plain as text. A button that opens a menu ends in a chevron and fills while its menu is open.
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
    }

    var title: String
    var style: Style = .secondary
    /// An icon before the title, such as the + of `+ Add`.
    var icon: Icon?
    /// Ends the button in a chevron: it opens a menu.
    var opensMenu = false
    /// Fills the button while its menu is open.
    var isOpen = false
    var isEnabled = true
    /// Fills the button in the search-match colour: Settings search found it.
    var highlighted = false
    var action: () -> Void

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(KitButtonFace(button: self))
            .clickablePointer(enabled: isEnabled)
            .disabled(!isEnabled)
            .accessibilityLabel(title)
    }

    fileprivate var isFilled: Bool { style == .primary || style == .danger }

    fileprivate var padding: CGFloat {
        style == .primary ? ButtonMetrics.primaryPadding : DesignTokens.Space.s12
    }

    fileprivate var foreground: RGBA {
        guard isEnabled else { return isFilled ? Theme.Color.textMuted : Theme.Color.textDisabled }
        switch style {
        case .primary, .danger: return Theme.Color.onAccent
        case .secondary, .plain: return Theme.Color.textBody
        case .destructive: return Theme.Color.statusError
        }
    }

    fileprivate func fill(hovering: Bool, pressing: Bool) -> RGBA? {
        if isFilled, !isEnabled { return Theme.Color.fillDisabled }
        switch style {
        case .primary: return Theme.Color.accent
        case .danger: return Theme.Color.statusError
        case .plain: return pressing ? Theme.Color.surfaceSelected : nil
        case .secondary, .destructive:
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
        let foreground = button.foreground.color
        HStack(spacing: DesignTokens.Space.s6) {
            if let icon = button.icon {
                SettingsIcon(data: icon.pathData)
                    .icon(size: ButtonMetrics.labelIcon, color: foreground, lineWidth: icon.strokeWidth)
            }
            Text(button.title)
                .font(
                    fonts.font(button.isFilled && button.isEnabled ? DesignTokens.Text.button : DesignTokens.Text.row)
                )
                .foregroundStyle(foreground)
                .lineLimit(1)
                .fixedSize()
            if button.opensMenu {
                SettingsIcon(data: Icon.chevronDown.pathData)
                    .icon(
                        size: ButtonMetrics.trailingIcon,
                        color: Theme.Color.textMuted.color,
                        lineWidth: Icon.chevronDown.strokeWidth
                    )
            }
        }
        .padding(.horizontal, button.padding)
        .frame(height: Metrics.dialogButtonHeight)
        .background(shape.fill(button.fill(hovering: hovering, pressing: pressing)?.color ?? .clear))
        .overlay(shape.strokeBorder(button.hasBorder ? Theme.Color.borderControl.color : .clear))
        .contentShape(shape)
        .onHover { hovering = $0 }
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

/// A short reason with what to do in the red box: `status-error` border on `status-error-fill`, 6-point corners, the
/// reason red, what to do in body text under it, the buttons that act on it, if any, under them.
struct ProblemBox<Actions: View>: View {
    var reason: String
    var detail: AttributedString?
    /// A way out at the end of the detail, such as Go up.
    var link: ProblemLink?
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
                HStack(spacing: DesignTokens.Space.s8) { actions }.padding(.top, DesignTokens.Space.s6)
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
    init(reason: String, detail: String?, link: ProblemLink? = nil, @ViewBuilder actions: () -> Actions) {
        self.init(reason: reason, detail: detail.map { AttributedString($0) }, link: link, actions: actions)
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
