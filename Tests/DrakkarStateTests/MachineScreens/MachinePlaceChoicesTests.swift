import DrakkarState
import Foundation
import Testing

@MainActor
struct MachinePlaceChoicesTests {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
    static let drakkar = URL(filePath: "/Users/me/Projects/drakkar/", directoryHint: .isDirectory)

    private func model() -> MachinesModel {
        MachinesModel(
            thisMac: Self.thisMac,
            servers: [Self.dev1, Self.home],
            places: [Self.drakkar: [MachinePlace(machine: Self.dev1, path: "~/projects/drakkar")]]
        )
    }

    @Test func aProjectsMenuAddsItToEachServerWithoutItAndRemovesItFromItsOwn() {
        let model = model()
        model.servers.append(MachineSummary(name: "dev-2", address: "deploy@dev-2"))
        #expect(
            model.placeChoices(forProjectAt: Self.drakkar, removable: ["dev-1"]) == [
                .addTo(machine: "dev-2", isEnabled: true), .removeFrom(machine: "dev-1", isEnabled: true),
                .addTo(machine: "home", isEnabled: false), .reason("home is offline since 14:02"),
            ]
        )
        // Without servers the menu has none of them.
        let alone = MachinesModel(thisMac: Self.thisMac)
        #expect(alone.placeChoices(forProjectAt: Self.drakkar, removable: []).isEmpty)
    }

    @Test func aServerOutOfReachIsNamedOnceUnderAllItsLines() {
        let model = model()
        let backend = URL(filePath: "/Users/me/Projects/backend/", directoryHint: .isDirectory)
        model.places[backend.standardizedFileURL] = [
            MachinePlace(machine: Self.dev1, path: "~/projects/backend"),
            MachinePlace(machine: Self.home, path: "~/backend"),
        ]
        #expect(
            model.placeChoices(forProjectAt: backend, removable: ["dev-1", "home", "This Mac", "gone"]) == [
                .removeFrom(machine: "dev-1", isEnabled: true), .removeFrom(machine: "home", isEnabled: false),
                .reason("home is offline since 14:02"),
            ]
        )
    }

    @Test func aProjectThatLivesOnlyOnAServerKeepsItsPlaceThere() {
        let model = model()
        let backend = URL(filePath: "/home/deploy/srv/backend/", directoryHint: .isDirectory)
        model.places[backend.standardizedFileURL] = [MachinePlace(machine: Self.dev1, path: "~/srv/backend")]
        model.serverOnly[backend.standardizedFileURL] = ServerOnlyProject(name: "backend", machine: "dev-1")
        #expect(
            model.placeChoices(forProjectAt: backend, removable: ["dev-1"]) == [
                .addTo(machine: "home", isEnabled: false), .removeFrom(machine: "dev-1", isEnabled: false),
                .reason("backend lives only on dev-1"), .reason("home is offline since 14:02"),
            ]
        )
        // Once it has a second place, its first may go.
        model.places[backend.standardizedFileURL]?.append(MachinePlace(machine: Self.home, path: "~/srv/backend"))
        #expect(model.placeChoices(forProjectAt: backend, removable: ["dev-1"]).isEmpty)
        // Welcome counts it on its server, not on this Mac.
        #expect(model.projectCount(on: "This Mac", of: [backend, Self.drakkar]) == 1)
        #expect(model.projectCount(on: "dev-1", of: [backend]) == 1)
    }
}
