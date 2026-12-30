import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

extension Harness {
    /// What this Mac's host keeps of the Mac's work and its hold off sleep.
    func hostAwake() async -> AwakeStatus? {
        await hooks.engine.withLock { $0 }?.awakeStatus
    }
}

/// Keeping this Mac awake while its own agents work: the window sends the user's setting to this Mac's host, which
/// holds the Mac, and shows what the host tells.
@MainActor
@Suite("Keeping this Mac awake", .hangGuard)
struct ThisMacAwakeTests {
    /// An open project with one claude tab whose agent has started and is idle.
    private func idleAgent(_ harness: Harness) async throws -> PaneModel {
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        return pane
    }

    private func prompt(_ pane: PaneModel, in harness: Harness) {
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
    }

    @Test("The setting reaches this Mac's host at the start, and the window shows what the host tells")
    func settingAtStart() async throws {
        let harness = Harness()
        _ = await harness.open()
        #expect(await eventually { await harness.hostAwake()?.enabled == true })
        #expect(await eventually { harness.store.thisMacAwake.status?.enabled == true })
        #expect(harness.store.thisMacAwake.status?.canHold == true)
    }

    @Test("A working agent of this Mac holds it through its host; the setting off lets it go at once, on holds again")
    func settingOnChange() async throws {
        let harness = Harness()
        let pane = try await idleAgent(harness)
        prompt(pane, in: harness)
        #expect(await eventually { harness.sleepHold.isHeld })
        #expect(await eventually { harness.store.thisMacAwake.status?.agents == 1 })
        #expect(harness.store.thisMacAwake.status?.holding == true)
        var off = harness.store.settings
        off.keepAwakeWhileWorking = false
        await harness.store.appSettings.save(off)
        #expect(await eventually { !harness.sleepHold.isHeld })
        #expect(await eventually { harness.store.thisMacAwake.status?.enabled == false })
        var on = off
        on.keepAwakeWhileWorking = true
        await harness.store.appSettings.save(on)
        #expect(await eventually { harness.sleepHold.isHeld })
        #expect(harness.sleepHold.holds == 2)
    }

    @Test("On battery with the setting off there a working agent holds nothing; the switch of the screen still does")
    func onBattery() async throws {
        let harness = Harness(power: TestPower(.battery))
        let pane = try await idleAgent(harness)
        prompt(pane, in: harness)
        #expect(await eventually { harness.sleepHold.isHeld })
        #expect(await eventually { harness.store.thisMacAwake.status?.onBattery == true })
        harness.store.screenAwake.toggle()
        var off = harness.store.settings
        off.keepAwakeOnBattery = false
        await harness.store.appSettings.save(off)
        #expect(await eventually { !harness.sleepHold.isHeld })
        #expect(await eventually { harness.store.thisMacAwake.status?.onBattery == false })
        #expect(harness.store.thisMacAwake.status?.enabled == true)
        #expect(harness.store.screenAwake.isOn && harness.screenHold.isHeld)
        harness.store.screenAwake.toggle()
        harness.store.screenAwake.toggle()
        #expect(harness.screenHold.isHeld && !harness.sleepHold.isHeld)
    }

    @Test("After the app's shutdown a changed setting goes to the host no more")
    func afterShutdown() async throws {
        let harness = Harness()
        _ = await harness.open()
        #expect(await eventually { await harness.hostAwake()?.enabled == true })
        await harness.store.shutdown()
        var off = harness.store.settings
        off.keepAwakeWhileWorking = false
        await harness.store.appSettings.save(off)
        await harness.hooks.engine.withLock { $0 }?.waitForQueued()
        #expect(await harness.hostAwake()?.enabled == true)
    }

    @Test("Another setting changed sends nothing to the host")
    func otherSetting() async throws {
        let harness = Harness()
        _ = await harness.open()
        #expect(await eventually { harness.store.thisMacAwake.status?.enabled == true })
        var changed = harness.store.settings
        changed.dockBadge.toggle()
        await harness.store.appSettings.save(changed)
        #expect(harness.store.thisMacAwake.status?.enabled == true)
    }

    @Test("An agent whose process died in its turn, its pane still open, no longer counts")
    func deadProcess() async throws {
        let harness = Harness()
        let pane = try await idleAgent(harness)
        prompt(pane, in: harness)
        #expect(await eventually { await harness.hostAwake()?.agents == 1 })
        harness.store.agentRuns.agentExited(pane, code: 1)
        #expect(await eventually { await harness.hostAwake()?.agents == 0 })
        #expect(await eventually { harness.store.thisMacAwake.status?.agents == 0 })
    }

    @Test("An agent whose pane closed no longer counts")
    func closedPane() async throws {
        let harness = Harness()
        let pane = try await idleAgent(harness)
        prompt(pane, in: harness)
        #expect(await eventually { await harness.hostAwake()?.agents == 1 })
        let project = try #require(harness.store.appWindows.projects.first)
        let tab = try #require(project.tabs.first { $0.panes[pane.id] != nil })
        project.tabState.close(tab, answer: .stop)
        #expect(await eventually { await harness.hostAwake()?.agents == 0 })
    }

    @Test("The agents at work in a server's place count for that server, never for this Mac")
    func serverAgents() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        #expect(harness.store.serverAgentsAtWork.isEmpty)
        let working = try #require(place.tabState.newTab(.claude).agentPane)
        let waiting = try #require(place.tabState.newTab(.claude).agentPane)
        // Started: a starting agent shows as working.
        working.isStarting = false
        waiting.isStarting = false
        working.status = .working
        waiting.status = .needsYou
        #expect(harness.store.serverAgentsAtWork == [result.hostId: 1])
        #expect(await eventually { harness.store.thisMacAwake.status != nil })
        #expect(harness.store.thisMacAwake.status?.agents == 0)
        // Keep awake is on, and the server's agents work: this Mac's host holds nothing for them.
        #expect(harness.store.thisMacAwake.status?.enabled == true)
        #expect(harness.store.thisMacAwake.status?.holding == false)
        #expect(!harness.sleepHold.isHeld)
        await server.client.disconnect()
    }
}
