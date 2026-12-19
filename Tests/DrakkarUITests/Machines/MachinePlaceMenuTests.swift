import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// Records what the user asks of the machines.
@MainActor
private final class Actions: MachineActing {
    var asked: [MachineAction] = []

    func perform(_ action: MachineAction) { asked.append(action) }
}

@MainActor
struct MachinePlaceMenuTests {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
    static let drakkar = URL(filePath: "/Users/me/Projects/drakkar/", directoryHint: .isDirectory)

    private func model(_ actions: Actions? = nil) -> MachinesModel {
        let model = MachinesModel(
            thisMac: Self.thisMac,
            servers: [Self.dev1, Self.home],
            places: [Self.drakkar: [MachinePlace(machine: Self.dev1, path: "~/projects/drakkar")]]
        )
        model.delegate = actions
        return model
    }

    @Test func deleteOnAHomeOtherServersShareSaysOnlyThisServersPartGoes() {
        #expect(
            RemoveMachineView.deleteNote(homeSharedWith: 0)
                == "~/.drakkar-host: its agents, their sign-in, secrets and session index. Only with Stop."
        )
        #expect(
            RemoveMachineView.deleteNote(homeSharedWith: 2)
                == "Only this server's part of ~/.drakkar-host: its runs, Inbox and caches. The home is shared with 2 "
                + "other servers, so the agents' sign-in, secrets and session index stay. Only with Stop."
        )
        #expect(RemoveMachineView.deleteNote(homeSharedWith: 1).contains("shared with 1 other server, so"))
    }

    @Test func aProjectsMenuAddsItToEachServerWithoutItAndRemovesItFromItsOwn() {
        let actions = Actions()
        let model = model(actions)
        let dev2 = MachineSummary(name: "dev-2", address: "deploy@dev-2")
        model.servers.append(dev2)
        let entries = model.placeEntries(forProjectAt: Self.drakkar, removable: ["dev-1"])
        let items = entries.compactMap { entry -> MenuItem? in
            if case .item(let item) = entry { item } else { nil }
        }
        #expect(
            items.map(\.title) == [
                "Add to dev-2…", "Remove from dev-1…", "Add to home…", "home is offline since 14:02",
            ]
        )
        #expect(items.map(\.isEnabled) == [true, true, false, false])
        items[0].action?()
        items[1].action?()
        #expect(
            actions.asked == [
                .addTo(project: Self.drakkar, machine: "dev-2"), .removeFrom(project: Self.drakkar, machine: "dev-1"),
            ]
        )
        // Without servers the menu has none of them.
        let alone = MachinesModel(thisMac: Self.thisMac)
        #expect(alone.placeEntries(forProjectAt: Self.drakkar, removable: []).isEmpty)
    }

    @Test func aProjectThatLivesOnlyOnAServerKeepsItsPlaceThere() {
        let model = model()
        let backend = URL(filePath: "/home/deploy/srv/backend/", directoryHint: .isDirectory)
        model.places[backend.standardizedFileURL] = [MachinePlace(machine: Self.dev1, path: "~/srv/backend")]
        model.serverOnly[backend.standardizedFileURL] = ServerOnlyProject(name: "backend", machine: "dev-1")
        let items = model.placeEntries(forProjectAt: backend, removable: ["dev-1"]).compactMap { entry -> MenuItem? in
            if case .item(let item) = entry { item } else { nil }
        }
        #expect(
            items.map(\.title) == [
                "Add to home…", "Remove from dev-1…", "backend lives only on dev-1", "home is offline since 14:02",
            ]
        )
        #expect(items.map(\.isEnabled) == [false, false, false, false])
        // Welcome counts it on its server, not on this Mac.
        #expect(model.projectCount(on: "This Mac", of: [backend, Self.drakkar]) == 1)
        #expect(model.projectCount(on: "dev-1", of: [backend]) == 1)
    }
}
