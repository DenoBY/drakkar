import DrakkarCore
import DrakkarState
import DrakkarTestSupport
import DrakkarUI
import Testing

@MainActor
struct RoundTripTests {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let dev2 = MachineSummary(name: "dev-2", address: "me@dev-2", health: .failed(.signInExpired([.claude])))
    static let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
    static let box = MachineSummary(name: "box", address: "me@box", health: .updating)

    @Test func itRoundsToWholeMillisecondsAndSaysSecondsFromOne() {
        #expect(RoundTrip(.microseconds(41_600)).text == "42 ms")
        #expect(RoundTrip(.microseconds(400)).text == "0 ms")
        #expect(RoundTrip(.microseconds(999_400)).text == "999 ms")
        #expect(RoundTrip(.microseconds(999_600)).text == "1.0 s")
        #expect(RoundTrip(.milliseconds(1_234)).text == "1.2 s")
        #expect(RoundTrip(.milliseconds(12_480)).text == "12.5 s")
    }

    @Test func itTurnsYellowFromThreeHundredMilliseconds() {
        #expect(!RoundTrip(milliseconds: 299).isSlow)
        #expect(RoundTrip(milliseconds: 299).color == Theme.Color.textMuted)
        #expect(RoundTrip(milliseconds: 300).isSlow)
        #expect(RoundTrip(milliseconds: 300).color == Theme.Color.statusWaiting)
        #expect(RoundTrip(milliseconds: 1_200).color == Theme.Color.statusWaiting)
    }

    @Test func itsTooltipNamesTheMachine() {
        #expect(RoundTrip(milliseconds: 42).toolTip(to: "HardBox") == "Round trip to HardBox: 42 ms")
    }

    @Test func itGoesWhileTheLinkIsDownOrTheSessionLost() async {
        #expect(RoundTrip.shows(for: nil))
        // The connection is up; only Claude's sign-in is gone.
        #expect(RoundTrip.shows(for: .signInExpired([.claude])))
        for link: PaneLink in [.reconnecting, .detached(since: "14:02"), .updating, .lost(at: "03:12")] {
            #expect(!RoundTrip.shows(for: link))
        }
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1])
        model.setRoundTrip(RoundTrip(milliseconds: 42), of: "dev-1")
        let watch = RoundTripWatch()
        watch.follow("dev-1", in: model, link: nil)
        #expect(await eventually { watch.shown == RoundTrip(milliseconds: 42) })
        #expect(!watch.label.isHidden)
        // The label goes at once: the strip under the terminal says it now.
        watch.follow("dev-1", in: model, link: .reconnecting)
        #expect(watch.shown == nil)
        #expect(watch.label.isHidden)
    }

    @Test func theFolderShrinksToItsEllipsisBeforeTheRoundTripGoes() {
        // 52 for `42 ms` and its gap, 12 for the folder's ellipsis.
        #expect(RoundTrip.fits(room: 300, width: 52, minimum: 12))
        #expect(RoundTrip.fits(room: 64, width: 52, minimum: 12))
        #expect(!RoundTrip.fits(room: 63, width: 52, minimum: 12))
    }

    @Test func everyPaneOfAServerShowsItsOneRoundTripAndThisMacsNone() async {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1, Self.dev2])
        let marks = MachineMarks(machines: model)
        marks.places[.branch("/srv/primrose")] = "dev-1"
        marks.places[.workspace("/srv/primrose-ws/ring")] = "dev-1"
        // The panes of dev-1: its main checkout, its workspace and an agent's copy no list marks.
        let copies = ["/srv/primrose", "/srv/primrose-ws/ring", "/srv/primrose/.claude/worktrees/a1"]
        let watches = copies.map { copy in
            let watch = RoundTripWatch()
            let machine = marks.machine(ofCopy: copy, place: "/srv/primrose", onServer: true)
            watch.follow(machine?.name, in: model, link: nil)
            return watch
        }
        let other = RoundTripWatch()
        other.follow("dev-2", in: model, link: nil)
        let mac = RoundTripWatch()
        let local = marks.machine(ofCopy: "/Users/me/primrose", place: "/Users/me/primrose", onServer: false)
        mac.follow(local?.name, in: model, link: nil)
        model.setRoundTrip(RoundTrip(milliseconds: 42), of: "dev-1")
        model.setRoundTrip(RoundTrip(milliseconds: 480), of: "dev-2")
        #expect(await eventually { watches.allSatisfy { $0.shown == RoundTrip(milliseconds: 42) } })
        #expect(await eventually { other.shown == RoundTrip(milliseconds: 480) })
        #expect(watches[0].label.toolTip == "Round trip to dev-1: 42 ms")
        #expect(other.shown?.isSlow == true)
        #expect(mac.shown == nil)
        #expect(model.roundTrip(to: "This Mac") == nil)
    }

    @Test func aHeartbeatOfOneServerRedrawsNothingOfAnothersPanes() async {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1, Self.dev2])
        model.setRoundTrip(RoundTrip(milliseconds: 42), of: "dev-1")
        model.setRoundTrip(RoundTrip(milliseconds: 50), of: "dev-2")
        let watch = RoundTripWatch()
        var changes = 0
        watch.onChange = { changes += 1 }
        watch.follow("dev-1", in: model, link: nil)
        #expect(await eventually { watch.shown == RoundTrip(milliseconds: 42) })
        let other = RoundTripWatch()
        other.follow("dev-2", in: model, link: nil)
        changes = 0
        model.setRoundTrip(RoundTrip(milliseconds: 61), of: "dev-2")
        #expect(await eventually { other.shown == RoundTrip(milliseconds: 61) })
        #expect(changes == 0)
        model.setRoundTrip(RoundTrip(milliseconds: 43), of: "dev-1")
        #expect(await eventually { watch.shown == RoundTrip(milliseconds: 43) })
        #expect(changes == 1)
    }

    @Test func aServerWhoseHostIsNotConnectedShowsNone() {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.home, Self.box])
        model.setRoundTrip(RoundTrip(milliseconds: 42), of: "home")
        model.setRoundTrip(RoundTrip(milliseconds: 42), of: "box")
        #expect(model.roundTrip(to: "home") == nil)
        #expect(model.roundTrip(to: "box") == nil)
    }

    @Test func aRenamedServerKeepsItsRoundTrip() {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1])
        model.setRoundTrip(RoundTrip(milliseconds: 42), of: "dev-1")
        model.servers[0].name = "build"
        model.renamed("dev-1", to: "build")
        #expect(model.roundTrip(to: "build") == RoundTrip(milliseconds: 42))
    }
}
