import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Keeping the Mac awake")
struct SleepKeeperTests {
    /// An open project with one claude tab whose agent has started and is idle.
    private func idleAgent(_ harness: Harness) async throws -> PaneModel {
        let project = await harness.open()
        harness.store.sleepKeeper.releaseDelay = .milliseconds(100)
        let pane = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        return pane
    }

    @Test("A working agent holds the guard; it is released a while after all agents stop")
    func holdAndRelease() async throws {
        let harness = Harness()
        let pane = try await idleAgent(harness)
        #expect(await eventually { !harness.sleepGuard.isHeld })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(await eventually { harness.sleepGuard.isHeld })
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        // Still held right after: a gap between tool calls must not let the Mac sleep.
        #expect(harness.sleepGuard.isHeld)
        #expect(await eventually { !harness.sleepGuard.isHeld })
    }

    @Test("Work that resumes within the delay keeps the same hold")
    func shortGap() async throws {
        let harness = Harness()
        let pane = try await idleAgent(harness)
        harness.store.sleepKeeper.releaseDelay = .seconds(60)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(await eventually { harness.sleepGuard.isHeld })
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        try? await Task.sleep(for: .milliseconds(50))
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.sleepGuard.isHeld)
        #expect(harness.sleepGuard.holds == 1)
    }

    @Test("Turning the setting off releases at once; quitting releases too")
    func settingOffAndQuit() async throws {
        let harness = Harness()
        let pane = try await idleAgent(harness)
        harness.store.sleepKeeper.releaseDelay = .seconds(60)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(await eventually { harness.sleepGuard.isHeld })
        var off = harness.store.settings
        off.keepAwakeWhileWorking = false
        await harness.store.saveSettings(off)
        #expect(await eventually { !harness.sleepGuard.isHeld })
        var on = off
        on.keepAwakeWhileWorking = true
        await harness.store.saveSettings(on)
        #expect(await eventually { harness.sleepGuard.isHeld })
        await harness.store.shutdown()
        #expect(!harness.sleepGuard.isHeld)
    }
}
