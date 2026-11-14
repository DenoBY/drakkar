import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// An automation moving between this process's engine, as a Mac's, and a Linux host's daemon, and back.
    @Suite(HangGuard(looks: 1200))
    struct AutomationMoveLinuxTests {
        @Test func anAutomationGoesToAServerAndBack() async throws {
            for machine in try LinuxMachines.require() {
                let mac = try await AutomationMoveTests.Machine.start()
                let (automation, entry) = try await AutomationMoveTests.make(on: mac)
                let home = try await FreshHome(on: machine).withFakeClaude()
                let client = home.client()
                _ = try await client.connect(over: try home.proxy())
                let server = HostAutomations(client: client)

                let export = try await mac.automations.export(entry.slug)
                let imported = try await server.import(export.package)
                #expect(imported == AutomationImport(slug: entry.slug, key: export.key, allowed: true), "\(machine)")
                let there = try #require(await server.list().first { $0.slug == entry.slug })
                #expect(there.isRunnable && there.isEnabled && there.hash == entry.hash, "\(machine)")
                #expect(try await server.read("data/seen.txt", in: entry.slug) == Data("42".utf8), "\(machine)")
                #expect(await server.runs(of: automation.id).count == 1, "\(machine)")
                // The same id again is refused there, by the folder that has it.
                var copy = export.package
                copy.slug = "copy"
                let refusal = await AutomationMoveTests.refusal { _ = try await server.import(copy) }
                #expect(refusal == .automationMove(.exists(slug: entry.slug)), "\(machine)")
                _ = try await mac.automations.deleteMoved(entry.slug, exported: export.key)

                // And back: the server's daemon gives it up the same way.
                let back = try await server.export(entry.slug)
                #expect(back.package.files == export.package.files, "\(machine)")
                let returned = try await mac.automations.import(back.package)
                #expect(returned.allowed, "\(machine)")
                _ = try await server.deleteMoved(entry.slug, exported: back.key)
                #expect(await server.list().isEmpty, "\(machine)")
                #expect(await mac.entry(entry.slug)?.isRunnable == true, "\(machine)")
                await client.disconnect()
                await home.remove()
            }
        }
    }
}
