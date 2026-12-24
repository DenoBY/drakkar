import DrakkarCore
import DrakkarModel
import SwiftUI

/// Sizes of the STATUS BAR group.
private enum StatusBarMetrics {
    /// `column-gap: 18px; row-gap: 4px` between the checkboxes.
    static let columnGap: CGFloat = DesignTokens.Space.s18
    static let rowGap: CGFloat = DesignTokens.Space.s4
    static let partHeight: CGFloat = DesignTokens.Size.s24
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
                ForEach(StatusBarPart.inStatusBar, id: \.self) { part in
                    KitCheckbox(isOn: model.settings.statusBarParts.contains(part), title: part.label) {
                        model.toggle(part)
                    }
                    .frame(height: StatusBarMetrics.partHeight)
                }
            }
            sample
        }
    }

    private var sample: some View {
        let pieces = UsageText.pieces(.settingsSample, parts: model.settings.statusBarParts)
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

struct SidebarLimitsControl: View {
    var model: SettingsModel

    var body: some View {
        KitCheckbox(
            isOn: model.settings.statusBarParts.contains(.limits),
            title: StatusBarPart.limits.label
        ) {
            model.toggle(.limits)
        }
        .frame(height: StatusBarMetrics.partHeight)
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
