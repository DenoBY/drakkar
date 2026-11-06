import AppKit
import SwiftUI

/// Fields that scroll on their own when they don't fit, with what stays in sight under them.
private struct FlowFieldsScroll<Fields: View, Note: View>: View {
    @ViewBuilder var fields: Fields
    @ViewBuilder var note: Note

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                fields
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .chromeScrollers()
            }
            .environment(\.liftsSettingsLists, true)
            note
        }
    }
}

/// The fields of what has no text under them, on all the height there is.
struct FlowFieldsPane<Fields: View, Note: View>: View {
    @ViewBuilder var fields: Fields
    /// What stays in sight under the fields, however they scroll.
    @ViewBuilder var note: Note

    var body: some View {
        FlowFieldsScroll {
            fields
        } note: {
            note
        }
        .drawsLiftedSettingsLists()
    }
}

/// The fields of a line over its text, with the border between them that drags.
///
/// The fields are as tall as they are until the border is dragged, and scroll on their own when they
/// don't fit; a double click puts the border back.
struct FlowFieldsSplit<Fields: View, Note: View, Part: View>: View {
    /// The height the border was dragged to, kept by the page; `nil` for as tall as the fields are.
    @Binding var height: Double?
    @ViewBuilder var fields: Fields
    /// What stays in sight under the fields, however they scroll.
    @ViewBuilder var note: Note
    /// What goes under the border.
    @ViewBuilder var part: Part
    /// The heights as last laid out, for a drag to start from.
    @State private var shownHeight: CGFloat = 0
    @State private var available: CGFloat = 0
    @State private var dragStart: CGFloat = 0

    var body: some View {
        FlowFieldsLayout(
            stored: height.map { CGFloat($0) },
            limits: FlowsSettingsMetrics.fieldsLimits,
            edgeThickness: Metrics.resizeHandleThickness
        ) {
            FlowFieldsScroll {
                fields
            } note: {
                note
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                shownHeight = $0
            }
            part
            FlowFieldsEdge {
                dragStart = shownHeight
            } drag: { distance in
                height = Double(
                    FlowsSettingsMetrics.fieldsLimits.height(stored: dragStart - distance, natural: 0, in: available)
                )
            } reset: {
                height = nil
            }
            .accessibilityHidden(true)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            available = $0
        }
        .drawsLiftedSettingsLists()
    }
}

/// How far the border above the text goes: the least the fields and what is under them keep.
nonisolated struct FlowFieldsLimits: Sendable {
    var fields: CGFloat
    var part: CGFloat

    /// The height of the fields within `available`: `stored`, else their `natural` height, keeping both
    /// minimums; where there is no room for both, the fields keep theirs.
    func height(stored: CGFloat?, natural: CGFloat, in available: CGFloat) -> CGFloat {
        min(max(stored ?? natural, fields), max(fields, available - part))
    }
}

/// Lays out the fields, what goes under them and the strip of the border between the two, in that order.
private struct FlowFieldsLayout: Layout {
    /// The height the border was dragged to; `nil` for as tall as the fields are.
    var stored: CGFloat?
    var limits: FlowFieldsLimits
    var edgeThickness: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions()
        return CGSize(width: size.width, height: max(size.height, limits.fields + limits.part))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let natural = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let height = limits.height(stored: stored, natural: natural, in: bounds.height)
        subviews[0].place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: bounds.width, height: height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + height),
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height - height)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + height - edgeThickness / 2),
            proposal: ProposedViewSize(width: bounds.width, height: edgeThickness)
        )
    }
}

/// The strip over the 1-point line above the text that drags it.
private struct FlowFieldsEdge: NSViewRepresentable {
    var begin: () -> Void
    /// How far the mouse is from the press; up is positive.
    var drag: (CGFloat) -> Void
    var reset: () -> Void

    func makeNSView(context: Context) -> DividerHandle {
        DividerHandle(.vertical)
    }

    func updateNSView(_ handle: DividerHandle, context: Context) {
        handle.onBegin = begin
        handle.onDrag = drag
        handle.onReset = reset
    }
}
