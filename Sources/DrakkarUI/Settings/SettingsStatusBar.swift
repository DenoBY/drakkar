import DrakkarCore
import DrakkarModel
import SwiftUI

/// Sizes of the STATUS BAR group.
private enum StatusBarMetrics {
    /// The checkboxes: 16-point boxes with 4-point corners, the label 8 after, rows 24 tall.
    static let box: CGFloat = 16
    static let boxRadius = DesignTokens.Radius.xs
    /// `column-gap: 18px; row-gap: 4px` between the checkboxes.
    static let columnGap = Scale.length(18)
    static let rowGap: CGFloat = DesignTokens.Space.s4
    /// The sample: `padding: 6px 10px`, mono 11 at `line-height: 1.55`.
    static let samplePadding = EdgeInsets(
        top: DesignTokens.Space.s6,
        leading: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s6,
        trailing: DesignTokens.Space.s10
    )
    static let sampleLineHeight: CGFloat = 1.55
}

/// The parts of the focused agent's usage in the window's status bar, and a sample that follows them as the bar
/// shows it.
struct StatusBarShowControl: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            FlowLayout(columnGap: StatusBarMetrics.columnGap, rowGap: StatusBarMetrics.rowGap) {
                ForEach(StatusBarPart.allCases, id: \.self) { part in
                    StatusBarCheckbox(label: part.label, isOn: model.settings.statusBarParts.contains(part)) {
                        model.toggle(part)
                    }
                }
            }
            sample
        }
    }

    private var sample: some View {
        let now = Date()
        let pieces = UsageText.pieces(.sample(now: now), parts: model.settings.statusBarParts, now: now)
        let line = pieces.reduce(into: AttributedString()) { line, piece in
            var run = AttributedString(piece.text)
            run.foregroundColor = piece.level.barColor.color
            line += run
        }
        let size = DesignTokens.Text.monoSmall.size
        return Text(line)
            .font(fonts.monoSmall)
            .lineSpacing(size * (StatusBarMetrics.sampleLineHeight - 1))
            .fixedSize(horizontal: false, vertical: true)
            .padding(StatusBarMetrics.samplePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTitlebar.color))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color)
            )
    }
}

/// A checkbox of the Show row: accent box with a dark tick when on.
private struct StatusBarCheckbox: View {
    var label: String
    var isOn: Bool
    var toggle: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s8) {
                ZStack {
                    RoundedRectangle(cornerRadius: StatusBarMetrics.boxRadius).fill(fill)
                    RoundedRectangle(cornerRadius: StatusBarMetrics.boxRadius).strokeBorder(border.color)
                    if isOn {
                        Text("✓")
                            .font(fonts.font(DesignTokens.Text.caption).bold())
                            .foregroundStyle(Theme.Color.onAccent.color)
                            // The value says on or off; the tick is not part of the name.
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: StatusBarMetrics.box, height: StatusBarMetrics.box)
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
