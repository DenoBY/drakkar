import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import DrakkarUI
import Foundation
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote

/// A server's name: typed at Connect a server, changed on its page while it works.
extension ServerMachinesTests {
    @Test func connectAddsTheServerByTheNameTyped() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1")))
        store.start()
        await store.serversLoaded()
        machines.perform(.connectServer)
        #expect(await eventually { machines.connecting != nil })
        let card = try #require(machines.connecting?.card)
        #expect(card.machineNames == ["This Mac"])
        #expect(card.nameField == "dev-4")
        card.nameField = "hetzner"
        card.pick(card.hosts[0])
        #expect(await eventually { machines.setup != nil })
        #expect(store.servers.map(\.name) == ["hetzner"])
        #expect(store.servers.first?.configHost == "dev-4")
        #expect(machines.setup?.name == "hetzner")
        machines.closeSetup(startingLink: false)
        await store.stop()
    }

    @Test func aRenameWhileOnlineKeepsTheLinkAndAllThatIsKnownOfTheServer() async throws {
        await host.tell(home: "/home/me")
        let (machines, store) = try await onlineServer()
        #expect(await eventually { store.reached["dev-1"] != nil })
        #expect(await eventually { machines.model.details["dev-1"]?.commits == "Novak.J · deno@example.com" })
        machines.model.selected = "dev-1"
        let link = try #require(store.link(of: "dev-1") as? RemoteHostClient)
        let connects = await host.params(of: "host.initialize").count
        let before = try #require(machines.model.details["dev-1"])

        #expect(machines.rename("dev-1", to: "This Mac") == "Another machine is named This Mac.")
        #expect(store.servers.map(\.name) == ["dev-1"])
        machines.perform(.rename("dev-1", to: "hetzner"))

        #expect(store.servers.map(\.name) == ["hetzner"])
        #expect(store.link(of: "hetzner") as? RemoteHostClient === link)
        #expect(store.reached["hetzner"]?.hostId == HostID(rawValue: "server-1"))
        #expect(machines.model.servers.map(\.name) == ["hetzner"])
        #expect(machines.model.servers.first?.health == .online)
        #expect(machines.model.selected == "hetzner")
        let after = try #require(machines.model.details["hetzner"])
        #expect(after.hostVersion == before.hostVersion)
        #expect(after.commits == before.commits)
        #expect(after.signIn == before.signIn)
        #expect(after.git == before.git)
        #expect(machines.model.details["dev-1"] == nil)
        // Not a new connection: the same one goes on.
        #expect(await host.params(of: "host.initialize").count == connects)
        #expect(await seen.sessions.first?.closed == 0)

        // What the link tells after the rename lands under the new name: a dropped connection comes back.
        await link.client.disconnect()
        #expect(await eventually { await host.params(of: "host.initialize").count > connects })
        #expect(await eventually { machines.model.servers.first?.health == .online && store.reached["hetzner"] != nil })
        #expect(store.reached["dev-1"] == nil)
        await store.stop()
    }

    @Test func aQuestionOfTheSshAfterARenameReachesTheSignInUnderWay() async throws {
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        let code = AskpassPrompt(kind: .verificationCode, text: "(me@dev-1) Verification code: ")
        let (machines, store) = try await reconnecting([password, code])
        #expect(machines.rename("dev-1", to: "hetzner") == nil)
        let card = try #require(machines.signingIn["hetzner"]?.model)
        for answer in ["pw", "123"] {
            #expect(await eventually { if case .question = card.stage { card.secret.isEmpty } else { false } })
            card.secret = answer
            card.confirm()
        }
        #expect(await eventually { machines.signingIn.isEmpty })
        #expect(await seen.sessions.first?.answers == [.text("pw"), .text("123")])
        await store.stop()
    }
}
