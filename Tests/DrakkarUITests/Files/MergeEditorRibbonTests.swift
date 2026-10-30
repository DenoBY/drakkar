import CoreGraphics
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Merge editor: the ribbons through the gutters and the dotted outline")
struct MergeEditorRibbonTests {
    /// A path's elements: the kind and its points.
    private func elements(of path: CGPath) -> [(CGPathElementType, [CGPoint])] {
        var result: [(CGPathElementType, [CGPoint])] = []
        path.applyWithBlock { element in
            let count =
                switch element.pointee.type {
                case .moveToPoint, .addLineToPoint: 1
                case .addQuadCurveToPoint: 2
                case .addCurveToPoint: 3
                case .closeSubpath: 0
                @unknown default: 0
                }
            result.append((element.pointee.type, (0..<count).map { element.pointee.points[$0] }))
        }
        return result
    }

    @Test("A band bends in an S across the bend: level at both ends, its control points over the middle")
    func band() {
        let parts = elements(of: MergeRibbon.band(across: 100..<144, from: 10..<32, to: 54..<76))
        #expect(parts.map(\.0) == [.moveToPoint, .addCurveToPoint, .addLineToPoint, .addCurveToPoint, .closeSubpath])
        #expect(parts[0].1 == [CGPoint(x: 100, y: 10)])
        #expect(parts[1].1 == [CGPoint(x: 122, y: 10), CGPoint(x: 122, y: 54), CGPoint(x: 144, y: 54)])
        #expect(parts[2].1 == [CGPoint(x: 144, y: 76)])
        #expect(parts[3].1 == [CGPoint(x: 122, y: 76), CGPoint(x: 122, y: 32), CGPoint(x: 100, y: 32)])
    }

    @Test("A column with no line of the change is a point, the band narrowing to a strip 2 high about it")
    func emptyIsStrip() {
        #expect(MergeRibbon.thick(50..<50) == 49..<51)
        #expect(MergeRibbon.thick(50..<72) == 50..<72)
        let parts = elements(of: MergeRibbon.band(across: 0..<44, from: 50..<50, to: 10..<32))
        #expect(parts[0].1 == [CGPoint(x: 0, y: 49)])
        #expect(parts[3].1.last == CGPoint(x: 0, y: 51))
        #expect(MergeRibbon.insertion(at: 50, across: 4..<78) == CGRect(x: 4, y: 49, width: 74, height: 2))
    }

    @Test("An edge of the outline runs from one edge of the gutter to the other, the S through the point above")
    func edgeEnds() {
        let edge = MergeRibbon.edge(through: 400..<568, bend: 478..<522, from: 30, to: 60)
        #expect(edge.flats.map(\.x) == [400..<478, 522..<568])
        #expect(edge.flats.map(\.border) == [30, 60])
        let parts = elements(of: edge.curve)
        #expect(parts.first?.1 == [CGPoint(x: 478, y: 29.5)])
        #expect(parts.last?.1 == [CGPoint(x: 500, y: 29.5), CGPoint(x: 500, y: 59.5), CGPoint(x: 522, y: 59.5)])
    }

    @Test("Dots fall on every third point of the canvas; the S's dashes start and end in step with them")
    func dots() {
        #expect(MergeRibbon.dots(across: 4..<14) == [6, 9, 12])
        #expect(MergeRibbon.dots(across: 0..<3) == [0])
        #expect(MergeRibbon.dots(across: 7..<8).isEmpty)
        // A level line across the bend keeps the pattern; its phase is where the bend's edge falls in a step.
        let level = MergeRibbon.dashes(length: 44, across: 478..<522)
        #expect(level.lengths == [1, 2])
        #expect(level.phase == 1)
        // A longer S squeezes the pattern so that it leaves off where the grid stands at the bend's far edge.
        let bent = MergeRibbon.dashes(length: 51, across: 478..<522)
        let period = bent.lengths[0] + bent.lengths[1]
        let steps = 51 / period * MergeEditorMetrics.dotStep
        #expect(abs(steps.truncatingRemainder(dividingBy: MergeEditorMetrics.dotStep) - 2) < 0.001)
        #expect(abs(period - MergeEditorMetrics.dotStep) < 0.2)
        #expect(abs(bent.lengths[1] - bent.lengths[0] * 2) < 0.001)
    }

    @Test("A gutter's edge shows where no fill covers it")
    func uncovered() {
        #expect(MergeRibbon.uncovered(0..<100, by: [50..<60, 10..<20, 15..<30]) == [0..<10, 30..<50, 60..<100])
        #expect(MergeRibbon.uncovered(0..<10, by: [-5..<3, 8..<20]) == [3..<8])
        #expect(MergeRibbon.uncovered(0..<10, by: [0..<10]).isEmpty)
        #expect(MergeRibbon.uncovered(0..<10, by: []) == [0..<10])
    }
}
