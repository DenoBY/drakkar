import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Status line in the app")
struct StatusLineStateTests {
    private func status(percent: Int) -> ClaudeStatusLine {
        ClaudeStatusLine(
            model: "Opus 5.5",
            context: .init(usedTokens: percent * 10_000, windowSize: 1_000_000, percent: percent)
        )
    }

    @Test("The row meter shows from 50%: yellow to 74%, coral from 75%, the fullest claude counts")
    func meterThresholds() async throws {
        let harness = Harness()
        let project = await harness.open()
        let store = harness.store
        let first = try #require(project.newTab(.claude).orderedPanes.first)
        let second = try #require(project.newTab(.claude).orderedPanes.first)
        #expect(project.mainContextMeter == nil)

        _ = store.statusLine(status(percent: 49), fromAgent: first.agentID)
        #expect(first.contextPercent == 49)
        #expect(project.mainContextMeter == nil)

        _ = store.statusLine(status(percent: 50), fromAgent: first.agentID)
        #expect(project.mainContextMeter == ContextMeter(percent: 50))
        #expect(project.mainContextMeter?.level == .warning)

        _ = store.statusLine(status(percent: 74), fromAgent: first.agentID)
        #expect(project.mainContextMeter?.level == .warning)

        _ = store.statusLine(status(percent: 81), fromAgent: second.agentID)
        #expect(project.mainContextMeter?.percent == 81)
        #expect(project.mainContextMeter?.level == .critical)

        project.paneExited(second, code: 0)
        #expect(project.mainContextMeter?.percent == 74)
    }

    @Test("The line has the ticked parts and is kept on the pane; an unknown pane still gets it")
    func rendersForPane() async throws {
        let harness = Harness()
        let project = await harness.open()
        let store = harness.store
        let pane = try #require(project.newTab(.claude).orderedPanes.first)
        var settings = store.settings
        settings.statusLineSegments.context = false
        await store.saveSettings(settings)
        let line = store.statusLine(status(percent: 60), fromAgent: pane.agentID)
        #expect(line == StatusLineRenderer.render(status(percent: 60), segments: settings.statusLineSegments))
        #expect(!line.contains("60%"))
        #expect(pane.claudeStatus == status(percent: 60))
        let unknown = store.statusLine(status(percent: 60), fromAgent: "nobody")
        #expect(unknown == line)
    }
}
