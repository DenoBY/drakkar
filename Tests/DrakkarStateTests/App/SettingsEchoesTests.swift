import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Settings echoes")
struct SettingsEchoesTests {
    private func settings(flow: String) -> Settings {
        var settings = Settings()
        settings.defaultFlow = flow
        return settings
    }

    /// Which of `received`, in order, are applied after `saved`.
    private func applied(saved: [String], received: [String]) -> [Bool] {
        var echoes = SettingsEchoes()
        for flow in saved { echoes.saved(settings(flow: flow)) }
        return received.map { echoes.shouldApply(settings(flow: $0)) }
    }

    @Test("The echo of a save a later save replaced is skipped; the last one is applied")
    func skipsEchoOfReplacedSave() {
        #expect(applied(saved: ["a", "b"], received: ["a", "b", "a"]) == [false, true, true])
    }

    @Test("One echo settles the saves before it, which the stream may have dropped")
    func droppedEchoes() {
        #expect(applied(saved: ["a", "b"], received: ["b", "a"]) == [true, true])
    }

    @Test("Settings this app did not save are applied, also while its own echoes are due")
    func changeFromElsewhere() {
        #expect(applied(saved: ["a"], received: ["outside", "a"]) == [true, true])
    }
}

@MainActor
@Suite("Settings echoes in the store", .hangGuard)
struct StoreSettingsEchoesTests {
    @Test("A change of the agents' proxy is not put back by the echo of the save before it, come before its own save")
    func proxyChangeOutlivesEarlierEcho() async throws {
        let harness = Harness(
            agentProxy: AgentProxyServices(
                keychain: MemoryKeychain(),
                claudeFolder: URL(filePath: "/nowhere/.claude", directoryHint: .isDirectory),
                readClaudeSettings: { nil },
                check: { _ in .failed("none") }
            )
        )
        _ = await harness.open()
        let proxy = try #require(harness.store.agentProxy)
        proxy.setMacMode(.custom)
        let earlier = harness.store.settings
        #expect(await eventually { harness.settings.current.withLock { $0 } == earlier })
        // Its echo reaches the store's stream before the next change, which is made before that one's save.
        harness.settings.echo(earlier)
        proxy.setMac(fields: AgentProxyFields(address: "http://p.example:1"), password: "")
        #expect(
            await eventually {
                harness.settings.current.withLock { $0.agentProxy?.fields.address } == "http://p.example:1"
            }
        )
        #expect(proxy.mac.fields.address == "http://p.example:1")
        #expect(harness.store.settings.agentProxy?.fields.address == "http://p.example:1")
    }

    @Test("Update references remembered and another change in the same turn are both kept")
    func rememberedReferencesKeepAnotherChange() async throws {
        let harness = Harness()
        let project = await harness.open()
        let files = FilesStore(
            project: project,
            services: FilesServices(files: FakeProjectFiles(), languageServers: { _ in NoLanguageServers() })
        )
        let before = harness.store.settings
        files.rememberUpdatesReferences(!before.updateReferencesOnRename)
        harness.store.appSettings.stopAskingBeforeClosingTab()
        #expect(harness.store.settings.updateReferencesOnRename != before.updateReferencesOnRename)
        #expect(!harness.store.settings.askBeforeClosingWorkingAgent)
        let both = harness.store.settings
        #expect(await eventually { harness.settings.current.withLock { $0 } == both })
        #expect(harness.store.settings == both)
    }

    @Test("Saves made one after another reach the settings file in that order: the last one stays")
    func savesKeepTheirOrder() async throws {
        let harness = Harness()
        _ = await harness.open()
        for flow in 0..<200 {
            var updated = harness.store.settings
            updated.defaultFlow = "flow-\(flow)"
            harness.store.appSettings.saveSoon(updated)
        }
        await harness.store.appSettings.save(harness.store.settings)
        #expect(harness.settings.current.withLock { $0.defaultFlow } == "flow-199")
    }
}
