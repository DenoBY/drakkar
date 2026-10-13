import AppKit

/// Turns SVG path data (`d` attributes from the boards) into a `CGPath`.
///
/// Supports the commands the boards' icons use: M L H V C S Q T A Z, absolute and relative.
/// Coordinates stay in SVG space (y down); ``IconView`` flips them while drawing.
package enum SVGPath {
    /// Parses `data`; unknown commands end the path where they start.
    package static func path(_ data: String) -> CGPath {
        var parser = Parser(data)
        return parser.parse()
    }

    private struct Parser {
        private let scalars: [Character]
        private var index = 0
        private let path = CGMutablePath()
        private var current = CGPoint.zero
        private var start = CGPoint.zero
        private var lastControl: CGPoint?

        init(_ data: String) {
            scalars = Array(data)
        }

        mutating func parse() -> CGPath {
            var command: Character?
            while true {
                skipSeparators()
                guard index < scalars.count else { break }
                let character = scalars[index]
                if character.isLetter {
                    command = character
                    index += 1
                } else if command == nil {
                    break
                }
                guard let active = command, run(active) else { break }
                // After a moveto, further coordinate pairs are implicit linetos.
                if active == "M" { command = "L" } else if active == "m" { command = "l" }
            }
            return path
        }

        private mutating func run(_ command: Character) -> Bool {
            let relative = command.isLowercase
            let origin = relative ? current : .zero
            switch command.uppercased() {
            case "M":
                guard let point = point(relativeTo: origin) else { return false }
                path.move(to: point)
                current = point
                start = point
                lastControl = nil
            case "L":
                guard let point = point(relativeTo: origin) else { return false }
                line(to: point)
            case "H":
                guard let x = number() else { return false }
                line(to: CGPoint(x: x + origin.x, y: current.y))
            case "V":
                guard let y = number() else { return false }
                line(to: CGPoint(x: current.x, y: y + origin.y))
            case "C":
                guard let first = point(relativeTo: origin), let second = point(relativeTo: origin),
                    let end = point(relativeTo: origin)
                else { return false }
                path.addCurve(to: end, control1: first, control2: second)
                lastControl = second
                current = end
            case "S":
                guard let second = point(relativeTo: origin), let end = point(relativeTo: origin) else { return false }
                let first = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                path.addCurve(to: end, control1: first, control2: second)
                lastControl = second
                current = end
            case "Q":
                guard let control = point(relativeTo: origin), let end = point(relativeTo: origin) else { return false }
                path.addQuadCurve(to: end, control: control)
                lastControl = control
                current = end
            case "T":
                guard let end = point(relativeTo: origin) else { return false }
                let control = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                path.addQuadCurve(to: end, control: control)
                lastControl = control
                current = end
            case "A":
                guard let rx = number(), let ry = number(), let rotation = number(), let large = flag(),
                    let sweep = flag(), let end = point(relativeTo: origin)
                else { return false }
                arc(to: end, radii: CGSize(width: rx, height: ry), rotation: rotation, large: large, sweep: sweep)
                lastControl = nil
            case "Z":
                path.closeSubpath()
                current = start
                lastControl = nil
            default:
                return false
            }
            return true
        }

        private mutating func line(to point: CGPoint) {
            path.addLine(to: point)
            current = point
            lastControl = nil
        }

        /// Adds an elliptical arc as cubic curves (SVG 1.1 implementation notes, F.6).
        private mutating func arc(to end: CGPoint, radii: CGSize, rotation: CGFloat, large: Bool, sweep: Bool) {
            var rx = abs(radii.width)
            var ry = abs(radii.height)
            guard rx > 0, ry > 0, end != current else {
                line(to: end)
                return
            }
            let phi = rotation * .pi / 180
            let cosPhi = cos(phi)
            let sinPhi = sin(phi)
            let dx = (current.x - end.x) / 2
            let dy = (current.y - end.y) / 2
            let x1 = cosPhi * dx + sinPhi * dy
            let y1 = -sinPhi * dx + cosPhi * dy
            let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
            if lambda > 1 {
                rx *= lambda.squareRoot()
                ry *= lambda.squareRoot()
            }
            let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
            let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
            var factor = (max(0, numerator) / denominator).squareRoot()
            if large == sweep { factor = -factor }
            let cx1 = factor * rx * y1 / ry
            let cy1 = -factor * ry * x1 / rx
            let center = CGPoint(
                x: cosPhi * cx1 - sinPhi * cy1 + (current.x + end.x) / 2,
                y: sinPhi * cx1 + cosPhi * cy1 + (current.y + end.y) / 2
            )
            let startAngle = angle(from: CGPoint(x: 1, y: 0), to: CGPoint(x: (x1 - cx1) / rx, y: (y1 - cy1) / ry))
            var delta = angle(
                from: CGPoint(x: (x1 - cx1) / rx, y: (y1 - cy1) / ry),
                to: CGPoint(x: (-x1 - cx1) / rx, y: (-y1 - cy1) / ry)
            )
            if !sweep && delta > 0 { delta -= 2 * .pi }
            if sweep && delta < 0 { delta += 2 * .pi }

            let segments = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
            let step = delta / CGFloat(segments)
            let kappa = 4 / 3 * tan(step / 4)
            var theta = startAngle
            for _ in 0..<segments {
                let next = theta + step
                let p1 = ellipsePoint(center, rx, ry, cosPhi, sinPhi, theta)
                let p2 = ellipsePoint(center, rx, ry, cosPhi, sinPhi, next)
                let d1 = ellipseDerivative(rx, ry, cosPhi, sinPhi, theta)
                let d2 = ellipseDerivative(rx, ry, cosPhi, sinPhi, next)
                path.addCurve(
                    to: p2,
                    control1: CGPoint(x: p1.x + kappa * d1.x, y: p1.y + kappa * d1.y),
                    control2: CGPoint(x: p2.x - kappa * d2.x, y: p2.y - kappa * d2.y)
                )
                theta = next
            }
            current = end
        }

        private func ellipsePoint(
            _ center: CGPoint,
            _ rx: CGFloat,
            _ ry: CGFloat,
            _ cosPhi: CGFloat,
            _ sinPhi: CGFloat,
            _ theta: CGFloat
        ) -> CGPoint {
            CGPoint(
                x: center.x + rx * cos(theta) * cosPhi - ry * sin(theta) * sinPhi,
                y: center.y + rx * cos(theta) * sinPhi + ry * sin(theta) * cosPhi
            )
        }

        private func ellipseDerivative(
            _ rx: CGFloat,
            _ ry: CGFloat,
            _ cosPhi: CGFloat,
            _ sinPhi: CGFloat,
            _ theta: CGFloat
        ) -> CGPoint {
            CGPoint(
                x: -rx * sin(theta) * cosPhi - ry * cos(theta) * sinPhi,
                y: -rx * sin(theta) * sinPhi + ry * cos(theta) * cosPhi
            )
        }

        private func angle(from u: CGPoint, to v: CGPoint) -> CGFloat {
            let sign: CGFloat = u.x * v.y - u.y * v.x < 0 ? -1 : 1
            let dot = u.x * v.x + u.y * v.y
            let length = (u.x * u.x + u.y * u.y).squareRoot() * (v.x * v.x + v.y * v.y).squareRoot()
            return sign * acos(max(-1, min(1, dot / length)))
        }

        private mutating func point(relativeTo origin: CGPoint) -> CGPoint? {
            guard let x = number(), let y = number() else { return nil }
            return CGPoint(x: x + origin.x, y: y + origin.y)
        }

        /// Arc flags may be written without separators (`a3 3 0 1 1-6 0`).
        private mutating func flag() -> Bool? {
            skipSeparators()
            guard index < scalars.count, scalars[index] == "0" || scalars[index] == "1" else { return nil }
            defer { index += 1 }
            return scalars[index] == "1"
        }

        private mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if index < scalars.count, scalars[index] == "-" || scalars[index] == "+" { index += 1 }
            var seenDot = false
            var seenDigit = false
            while index < scalars.count {
                let character = scalars[index]
                if character.isNumber {
                    seenDigit = true
                } else if character == ".", !seenDot {
                    seenDot = true
                } else if character == "e" || character == "E" {
                    index += 1
                    if index < scalars.count, scalars[index] == "-" || scalars[index] == "+" { index += 1 }
                    continue
                } else {
                    break
                }
                index += 1
            }
            guard seenDigit, let value = Double(String(scalars[begin..<index])) else {
                index = begin
                return nil
            }
            return CGFloat(value)
        }

        private mutating func skipSeparators() {
            while index < scalars.count, scalars[index] == " " || scalars[index] == "," || scalars[index].isNewline {
                index += 1
            }
        }
    }
}
