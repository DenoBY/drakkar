import AppKit

struct WheelGesture {
    enum Axis {
        case horizontal
        case vertical
    }

    struct Move {
        var x: CGFloat
        var y: CGFloat
        var phase: NSEvent.Phase = []
        var momentum: NSEvent.Phase = []

        fileprivate var axis: Axis? {
            if x == 0, y == 0 { return nil }
            return abs(x) > abs(y) ? .horizontal : .vertical
        }

        fileprivate var isOfWheelWithoutPhases: Bool { phase.isEmpty && momentum.isEmpty }
        fileprivate var startsGesture: Bool { !phase.isDisjoint(with: [.mayBegin, .began]) }
        fileprivate var endsGesture: Bool { !phase.isDisjoint(with: [.ended, .cancelled]) }
    }

    private var kept: Axis?

    mutating func axis(of move: Move) -> Axis? {
        if move.isOfWheelWithoutPhases { return move.axis ?? .vertical }
        if move.startsGesture { kept = nil }
        kept = kept ?? move.axis
        return kept ?? (move.endsGesture ? .vertical : nil)
    }
}
