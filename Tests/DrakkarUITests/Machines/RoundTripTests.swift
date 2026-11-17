import DrakkarCore
import DrakkarUI
import Testing

@MainActor
struct RoundTripTests {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let dev2 = MachineSummary(name: "dev-2", address: "me@dev-2", health: .failed(.signInExpired))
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

    @Test func itGoesWhileTheLinkIsDownOrTheSessionLost() {
        let trip = RoundTrip(milliseconds: 42)
        #expect(RoundTrip.shown(trip, link: nil) == trip)
        // The connection is up; only Claude's sign-in is gone.
        #expect(RoundTrip.shown(trip, link: .signInExpired) == trip)
        for link: PaneLink in [.reconnecting, .detached(since: "14:02"), .updating, .lost(at: "03:12")] {
            #expect(RoundTrip.shown(trip, link: link) == nil)
        }
    }

    @Test func theFolderShrinksToItsEllipsisBeforeTheRoundTripGoes() {
        // 52 for `42 ms` and its gap, 12 for the folder's ellipsis.
        #expect(RoundTrip.fits(room: 300, width: 52, minimum: 12))
        #expect(RoundTrip.fits(room: 64, width: 52, minimum: 12))
        #expect(!RoundTrip.fits(room: 63, width: 52, minimum: 12))
    }

    @Test func everyPaneOfAServerShowsItsOneRoundTripAndThisMacsNone() {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1, Self.dev2])
        let marks = MachineMarks(machines: model)
        model.roundTrips = ["dev-1": RoundTrip(milliseconds: 42), "dev-2": RoundTrip(milliseconds: 480)]
        marks.places[.branch("/srv/primrose")] = "dev-1"
        marks.places[.workspace("/srv/primrose-ws/ring")] = "dev-1"
        marks.places[.branch("/srv/sundial")] = "dev-2"
        for copy in ["/srv/primrose", "/srv/primrose-ws/ring", "/srv/primrose/.claude/worktrees/a1"] {
            #expect(marks.roundTrip(ofCopy: copy, place: "/srv/primrose", onServer: true)?.milliseconds == 42)
        }
        #expect(marks.roundTrip(ofCopy: "/srv/sundial", place: "/srv/sundial", onServer: true)?.milliseconds == 480)
        #expect(marks.roundTrip(ofCopy: "/Users/me/primrose", place: "/Users/me/primrose", onServer: false) == nil)
        #expect(model.roundTrip(to: "This Mac") == nil)
    }

    @Test func aServerWhoseHostIsNotConnectedShowsNone() {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.home, Self.box])
        model.roundTrips = ["home": RoundTrip(milliseconds: 42), "box": RoundTrip(milliseconds: 42)]
        #expect(model.roundTrip(to: "home") == nil)
        #expect(model.roundTrip(to: "box") == nil)
    }

    @Test func aRenamedServerKeepsItsRoundTrip() {
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1])
        model.roundTrips["dev-1"] = RoundTrip(milliseconds: 42)
        model.servers[0].name = "build"
        model.renamed("dev-1", to: "build")
        #expect(model.roundTrip(to: "build") == RoundTrip(milliseconds: 42))
    }
}
