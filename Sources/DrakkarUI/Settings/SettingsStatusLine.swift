import DrakkarCore
import SwiftUI

/// Sizes of the STATUS LINE group: the options of an agent's status line.
private enum StatusLineMetrics {
    /// The checkboxes: 16-point boxes with 4-point corners, the label 8 after, rows 24 tall.
    static let box: CGFloat = 16
    static let boxRadius: CGFloat = 4
    static let tick: CGFloat = 11
    /// `column-gap: 18px; row-gap: 4px` between the checkboxes.
    static let columnGap = Scale.length(18)
    static let rowGap = Scale.length(4)
    /// The sample: `padding: 8px 12px`, mono 11 at `line-height: 1.55`.
    static let samplePadding = EdgeInsets(
        top: Scale.length(8),
        leading: Scale.length(12),
        bottom: Scale.length(8),
        trailing: Scale.length(12)
    )
    static let sampleLineHeight: CGFloat = 1.55
}

/// Drakkar / Mine / Off, the user's command under Mine, and the hint.
struct StatusLineModeControl: View {
    var model: SettingsModel
    var agent: AgentKind
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            SettingsSegmented(
                options: [
                    SettingsSegment(id: StatusLineMode.drakkar.rawValue, label: "Drakkar"),
                    SettingsSegment(
                        id: StatusLineMode.mine.rawValue,
                        label: "Mine",
                        isEnabled: model.hasOwnStatusLine(agent)
                    ),
                    SettingsSegment(id: StatusLineMode.off.rawValue, label: "Off"),
                ],
                selected: model.statusLineMode(of: agent).rawValue
            ) { id in
                if let mode = StatusLineMode(rawValue: id) { model.useStatusLine(mode, for: agent) }
            }
            if model.statusLineMode(of: agent) == .mine, let command = model.ownStatusLines[agent] {
                Text(command)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Size.control, alignment: .leading)
                    .modifier(SettingsFieldBackground())
                    .frame(maxWidth: SettingsMetrics.pathWidth, alignment: .leading)
            }
            Text(hint)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: SettingsMetrics.hintWidth, alignment: .leading)
        }
    }

    /// The hint, the agent's settings file in mono.
    private var hint: AttributedString {
        let (before, after): (String, String) =
            switch model.statusLineMode(of: agent) {
            case .drakkar:
                model.hasOwnStatusLine(agent) || model.ownStatusLines[agent] == nil
                    ? ("Drakkar draws the line under \(agent.name)’s prompt. Your ", " is not changed.")
                    : ("Drakkar draws the line under \(agent.name)’s prompt. Mine: no statusLine in ", ".")
            case .mine: ("Your own statusLine from ", ", as \(agent.name) shows it everywhere.")
            case .off: ("No line under \(agent.name)’s prompt. Your ", " is not changed.")
            }
        var path = AttributedString(model.statusLineSettings(of: agent))
        path.font = fonts.monoSmall
        path.foregroundColor = Theme.Color.textBody.color
        return AttributedString(before) + path + AttributedString(after)
    }
}

/// The parts of Drakkar's line, and a sample that follows them; shown only in the Drakkar mode.
struct StatusLineShowControl: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            FlowLayout(columnGap: StatusLineMetrics.columnGap, rowGap: StatusLineMetrics.rowGap) {
                ForEach(StatusLineSegment.allCases, id: \.self) { segment in
                    StatusLineCheckbox(label: segment.label, isOn: model.settings.statusLineSegments.contains(segment))
                    {
                        model.toggle(segment)
                    }
                }
            }
            sample
        }
    }

    private var sample: some View {
        let pieces = StatusLineRenderer.pieces(
            .sample(),
            segments: model.settings.statusLineSegments
        )
        let line = pieces.reduce(into: AttributedString()) { line, piece in
            var run = AttributedString(piece.text)
            run.foregroundColor = Self.color(piece.style).color
            line += run
        }
        let size = DesignTokens.Text.monoSmall.size
        return Text(line)
            .font(fonts.monoSmall)
            .lineSpacing(size * (StatusLineMetrics.sampleLineHeight - 1))
            .fixedSize(horizontal: false, vertical: true)
            .padding(StatusLineMetrics.samplePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color)
            )
    }

    /// The terminal colour each style gets under an agent, as the proxy prints it.
    private static func color(_ style: StatusLinePiece.Style) -> RGBA {
        switch style {
        case .plain: Theme.Color.termForeground
        case .warning: Theme.Color.ansi3
        case .critical: Theme.Color.ansi1
        }
    }
}

/// A checkbox of the Show row: accent box with a dark tick when on.
private struct StatusLineCheckbox: View {
    var label: String
    var isOn: Bool
    var toggle: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s8) {
                ZStack {
                    RoundedRectangle(cornerRadius: StatusLineMetrics.boxRadius).fill(fill)
                    RoundedRectangle(cornerRadius: StatusLineMetrics.boxRadius).strokeBorder(border.color)
                    if isOn {
                        Text("✓")
                            .font(.system(size: StatusLineMetrics.tick, weight: .bold))
                            .foregroundStyle(Theme.Color.backdrop.color)
                    }
                }
                .frame(width: StatusLineMetrics.box, height: StatusLineMetrics.box)
                Text(label)
                    .font(fonts.body)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: SettingsMetrics.segmentHeight)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
    }

    private var fill: Color {
        isOn ? Theme.Color.accent.color : .clear
    }

    private var border: RGBA {
        isOn ? Theme.Color.accent : Theme.Color.textFaint
    }
}

/// Lays its views out in rows, wrapping to the next row when one does not fit (`flex-wrap: wrap`).
private struct FlowLayout: Layout {
    var columnGap: CGFloat
    var rowGap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = place(subviews, width: proposal.width ?? .infinity)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, place(subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + rowGap
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + columnGap
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}
