import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Keeping the Mac awake")
struct SleepKeeperTests {
    /// An open project with one claude tab whose agent has started and is idle.
    private func idleAgent(_ harness: Harness) async -> PaneModel? {
        let project = await harness.open()
        harness.store.sleepKeeper.releaseDelay = .milliseconds(100)
        guard let pane = project.newTab(.claude).agentPane else { return nil }
        harness.store.handle(HookEvent(name: .sessionStart, sessionID: "s", agentID: pane.agentID))
        return pane
    }

    @Test("A working agent holds the guard; it is released a while after all agents stop")
    func holdAndRelease() async {
        let harness = Harness()
        guard let pane = await idleAgent(harness) else {
            Issue.record("expected a claude pane")
            return
        }
        #expect(await eventually { !harness.sleepGuard.isHeld })
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        #expect(await eventually { harness.sleepGuard.isHeld })
        harness.store.handle(HookEvent(name: .stop, sessionID: "s", agentID: pane.agentID))
        // Still held right after: a gap between tool calls must not let the Mac sleep.
        #expect(harness.sleepGuard.isHeld)
        #expect(await eventually { !harness.sleepGuard.isHeld })
    }

    @Test("Work that resumes within the delay keeps the same hold")
    func shortGap() async {
        let harness = Harness()
        guard let pane = await idleAgent(harness) else { return }
        harness.store.sleepKeeper.releaseDelay = .seconds(60)
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        #expect(await eventually { harness.sleepGuard.isHeld })
        harness.store.handle(HookEvent(name: .stop, sessionID: "s", agentID: pane.agentID))
        try? await Task.sleep(for: .milliseconds(50))
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.sleepGuard.isHeld)
        #expect(harness.sleepGuard.holds == 1)
    }

    @Test("Turning the setting off releases at once; quitting releases too")
    func settingOffAndQuit() async {
        let harness = Harness()
        guard let pane = await idleAgent(harness) else { return }
        harness.store.sleepKeeper.releaseDelay = .seconds(60)
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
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
