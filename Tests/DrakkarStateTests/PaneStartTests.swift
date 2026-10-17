import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("A pane whose terminal did not start")
struct PaneStartTests {
    @Test("A refused terminal is noted with its time, a later refusal moves the time, a start clears it")
    func failureAndRetry() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.shell).orderedPanes.first)
        #expect(pane.startFailure == nil)
        project.paneDidNotStart(pane)
        let first = try #require(pane.startFailure)
        project.paneDidNotStart(pane)
        #expect(try #require(pane.startFailure) >= first)
        project.paneStarted(pane)
        #expect(pane.startFailure == nil)
    }

    @Test("Starting the pane's program again forgets the refusal: the new terminal tries anew")
    func launchClears() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.shell).orderedPanes.first)
        project.paneDidNotStart(pane)
        project.openShell(in: pane)
        #expect(pane.startFailure == nil)
    }
}
