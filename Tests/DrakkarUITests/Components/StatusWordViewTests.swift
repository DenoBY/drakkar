import AppKit
import DrakkarCore
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Status word view")
struct StatusWordViewTests {
    private func visibleWords(_ view: StatusWordView) -> [String] {
        view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
    }

    private func dot(_ view: StatusWordView) -> StatusDotView? {
        view.subviews.compactMap { $0 as? StatusDotView }.first
    }

    @Test("A calm status shows its dot alone, as wide as the dot, its word in the tooltip")
    func calmDotAlone() {
        let view = StatusWordView(diameter: Metrics.dotMedium)
        for status in [AgentStatus.working, .idle, .done, .waiting(agents: 0)] {
            view.show(status)
            #expect(visibleWords(view).isEmpty)
            #expect(view.intrinsicContentSize.width == Metrics.dotMedium)
            #expect(view.toolTip == status.word)
            #expect(dot(view)?.style == status.dotStyle)
        }
    }

    @Test("Needs you, the usage limit and an error keep their word beside the dot, no tooltip")
    func loudKeepsWord() {
        let view = StatusWordView(diameter: Metrics.dotMedium)
        for status in [AgentStatus.needsYou, .limit(resetsAt: nil), .error] {
            view.show(status)
            #expect(visibleWords(view) == [status.word])
            #expect(view.toolTip == nil)
        }
    }

    @Test("Waiting on background work shows the work alone, the whole word in the tooltip")
    func waitingWork() {
        let view = StatusWordView()
        let status = AgentStatus.waiting(agents: 1)
        view.show(status, word: status.word)
        #expect(visibleWords(view) == ["1 agent"])
        #expect(view.toolTip == "waiting · 1 agent")
    }

    @Test("A word leading the dot ends 6 before it; the dot ends the view")
    func wordLeads() throws {
        let view = StatusWordView(diameter: Metrics.dotMedium, wordLeads: true)
        view.show(.needsYou)
        view.frame = NSRect(origin: .zero, size: view.intrinsicContentSize)
        view.layoutSubtreeIfNeeded()
        let dotFrame = try #require(dot(view)?.frame)
        let word = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(dotFrame.maxX == view.bounds.width)
        #expect(word.frame.minX == 0)
        #expect(word.frame.maxX == dotFrame.minX - CGFloat(DesignTokens.Space.s6))
    }

    @Test("Free text marked calm shows the dot alone with the text in the tooltip")
    func freeTextCalm() {
        let view = StatusWordView()
        view.show(.working, word: "working", isCalm: true)
        #expect(visibleWords(view).isEmpty)
        #expect(view.toolTip == "working")
        view.show(.error, word: "failed")
        #expect(visibleWords(view) == ["failed"])
        #expect(view.toolTip == nil)
    }
}
