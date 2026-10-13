import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@Test("SVG paths with lines, curves and arcs fill the expected box on the 24-point grid")
func svgBounds() {
    let box = SVGPath.path("M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z")
        .boundingBoxOfPath
    #expect(abs(box.minX - 3) < 0.01 && abs(box.maxX - 21) < 0.01)
    #expect(abs(box.minY - 5) < 0.01 && abs(box.maxY - 19) < 0.01)
    let circle = SVGPath.path("M18 11a7 7 0 1 1-14 0 7 7 0 0 1 14 0z").boundingBoxOfPath
    #expect(abs(circle.width - 14) < 0.1 && abs(circle.height - 14) < 0.1)
}

@Test("Arc flags written without separators parse, as the boards write them")
func svgCompactFlags() {
    let box = SVGPath.path("M21 6a3 3 0 1 1-6 0 3 3 0 0 1 6 0").boundingBoxOfPath
    #expect(abs(box.width - 6) < 0.1 && abs(box.height - 6) < 0.1)
}

@Test("Every icon parses to a path inside the 24-point grid")
func iconsParse() {
    for icon in Icon.allCases {
        let box = icon.path.boundingBoxOfPath
        #expect(!box.isEmpty || box.width > 0 || box.height > 0, "\(icon)")
        #expect(box.minX >= 0 && box.maxX <= 24 && box.minY >= 0 && box.maxY <= 24, "\(icon)")
    }
}

@Test("Statuses map to the dots of the design: red errors, yellow needs you, ring for idle")
func statusDots() {
    #expect(AgentStatus.working.dotStyle == .working)
    #expect(AgentStatus.needsYou.dotStyle == .waiting)
    #expect(AgentStatus.done.dotStyle == .done)
    #expect(AgentStatus.exited(code: 1).dotStyle == .error)
    #expect(AgentStatus.notFound.dotStyle == .error)
    #expect(AgentStatus.idle.dotStyle == .idle)
    #expect(AgentStatus.stopped.dotStyle == .idle)
}
