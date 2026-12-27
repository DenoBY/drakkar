import AppKit
import DrakkarModel
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Which quieter parts of the exit strip fit")
struct ExitStripFitTests {
    private func fit(room: CGFloat) -> ExitStrip.Fit {
        ExitStrip.Fit(room: room, note: 150, detail: 110, key: 80)
    }

    @Test("Everything shows while it fits")
    func wide() {
        let all = fit(room: 340)
        #expect(all.showsNote && all.showsDetail && all.showsKey)
    }

    @Test("As it narrows, the note goes first, then the code and time, then the key's hint")
    func narrowing() {
        let noNote = fit(room: 339)
        #expect(!noNote.showsNote && noNote.showsDetail && noNote.showsKey)
        let noDetail = fit(room: 189)
        #expect(!noDetail.showsNote && !noDetail.showsDetail && noDetail.showsKey)
        let nothing = fit(room: 79)
        #expect(!nothing.showsNote && !nothing.showsDetail && !nothing.showsKey)
    }

    @Test("A quiet exit has no code and time to give way")
    func noDetail() {
        let quiet = ExitStrip.Fit(room: 230, note: 150, detail: 0, key: 80)
        #expect(quiet.showsNote && quiet.showsKey)
    }
}

@MainActor
@Suite("What the exit strip says")
struct ExitStripShownTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private var time: String { date.formatted(date: .omitted, time: .shortened) }

    @Test("An agent that exited with code 0 shows no code and no time")
    func quietExit() {
        let shown = ExitStrip.Shown.exited(PaneExit(code: 0, date: date), of: .claude)
        #expect(shown == ExitStrip.Shown(lead: .mark(.claude), title: "Claude exited", detail: ""))
    }

    @Test("An agent that exited with another code shows the code and the time")
    func failedExit() {
        let shown = ExitStrip.Shown.exited(PaneExit(code: 1, date: date), of: .claude)
        #expect(shown.detail == "(code 1) · \(time)")
    }

    @Test("Scratch reconnecting to its server leads with a grey dot and names its agent; its other links are a pane's")
    func scratchLink() {
        #expect(
            ExitStrip.Shown.scratchLink(.reconnecting, on: "dev-1", agent: .claude)
                == ExitStrip.Shown(
                    lead: .dot(.quiet),
                    title: "Reconnecting to dev-1…",
                    detail: "",
                    note: "Claude keeps running there",
                    isQuiet: true
                )
        )
        #expect(
            ExitStrip.Shown.scratchLink(.lost(at: "03:12"), on: "dev-1", agent: .claude)
                == .link(.lost(at: "03:12"), on: "dev-1")
        )
    }

    @Test("A place's main pane on a reconnecting server: the quiet strip names the server, the header no link word")
    func placeMainReconnecting() throws {
        let marks = MachineMarks(
            machines: MachinesModel(
                thisMac: MachineSummary(name: "This Mac", address: "Mac", kind: .thisMac),
                servers: [MachineSummary(name: "HardBox", address: "me@hardbox", health: .connecting)]
            )
        )
        marks.places[.branch("/srv/primrose")] = "HardBox"
        marks.links["HardBox"] = .reconnecting
        let link = marks.link(ofCopy: "/srv/primrose", place: "/srv/primrose", onServer: true, running: .claude)
        let look = try #require(PaneLinkLook(link, on: "HardBox", kind: .claude))
        #expect(look.strip == .linkQuiet)
        #expect(look.shown.title == "Reconnecting to HardBox…")
        #expect(look.shown.isQuiet)
        #expect(look.headerWord == nil)
        let shell = try #require(PaneLinkLook(link, on: "HardBox", kind: .shell))
        #expect(shell.shown.note == "The shell keeps running there.")
    }

    @Test("Only a link the user acts on puts its word in the header; Claude's sign-in is no shell's business")
    func headerWord() {
        #expect(PaneLinkLook(.signInExpired([.claude]), on: "dev-1", kind: .claude)?.headerWord == "sign-in expired")
        #expect(PaneLinkLook(.lost(at: "03:12"), on: "dev-1", kind: .claude)?.headerWord == "lost")
        #expect(PaneLinkLook(.lost(at: "03:12"), on: "dev-1", kind: .claude)?.strip == .linkLost)
        #expect(PaneLinkLook(.detached(since: "21:40"), on: "dev-1", kind: .claude)?.headerWord == nil)
        #expect(PaneLinkLook(.updating, on: "dev-1", kind: .claude)?.headerWord == nil)
        #expect(PaneLinkLook(.signInExpired([.claude]), on: "dev-1", kind: .shell) == nil)
        #expect(PaneLinkLook(.signInExpired([.codex]), on: "dev-1", kind: .claude) == nil)
        let newer = PaneLink.serverIsNewer(NewerServer(server: "0.13.0", mac: "0.12.1"))
        #expect(PaneLinkLook(newer, on: "dev-1", kind: .claude)?.headerWord == "update Drakkar")
        #expect(PaneLinkLook(newer, on: "dev-1", kind: .shell)?.strip == .linkUpdate)
        #expect(ExitStrip.Kind.linkUpdate.primary == "Update Drakkar…")
        #expect(PaneLinkLook(nil, on: "dev-1", kind: .claude) == nil)
    }

    @Test("A crash with a session to go on with says the session is kept; a clean exit does not")
    func keptSession() {
        let crash = PaneExit(code: 1, date: date)
        #expect(ExitStrip.Shown.exited(crash, of: .codex, keepsSession: true).note == "Its session is kept.")
        #expect(ExitStrip.Shown.exited(crash, of: .codex).note == nil)
        let clean = PaneExit(code: 0, date: date)
        #expect(ExitStrip.Shown.exited(clean, of: .codex, keepsSession: true).note == nil)
    }

    @Test("A terminal that did not start shows the time of the failure")
    func startFailed() {
        let shown = ExitStrip.Shown.startFailed(at: date)
        #expect(shown == ExitStrip.Shown(lead: .dot(.error), title: "Terminal didn’t start", detail: time))
    }

    @Test(
        "However narrow the strip, the note, the code and time, and the key's hint stay clear of the buttons",
        arguments: [
            ExitStrip.Kind.paneExited, .startFailed, .scratchExited, .linkLost, .linkSignIn, .linkUpdate,
            .serverStartFailed, .serverSetUp, .scratchLost, .hooksRefused, .flowRefused,
        ]
    )
    func clearOfButtons(kind: ExitStrip.Kind) {
        let strip = ExitStrip(kind)
        let shown: ExitStrip.Shown =
            switch kind {
            case .startFailed: .startFailed(at: date)
            case .paneExited, .scratchExited: .exited(PaneExit(code: 1, date: date), of: .claude)
            case .linkLost, .scratchLost: .link(.lost(at: "03:12"), on: "dev-1")
            case .hooksRefused: .caution(.hooksRefused, of: .codex)
            case .flowRefused:
                .caution(
                    .flowRefused("Error: unknown configuration field `hooks.Notification` for -c/--config."),
                    of: .codex
                )
            case .linkUpdate: .link(.serverIsNewer(NewerServer(server: "0.13.0", mac: "0.12.1")), on: "dev-1")
            case .linkSignIn, .linkQuiet: .link(.signInExpired([.claude]), on: "dev-1")
            case .serverStartFailed: .startFailed(at: date, because: "dev-1: No space left on device.")
            case .serverSetUp: .startFailed(at: date, because: "Claude Code isn't installed on dev-1.")
            }
        strip.show(shown)
        for width in stride(from: CGFloat(960), through: 380, by: -20) {
            strip.frame = NSRect(x: 0, y: 0, width: width, height: PaneMetrics.exitStripHeight)
            strip.needsLayout = true
            strip.layoutSubtreeIfNeeded()
            // The Cancel of notes waiting in the pane is a button too, hidden while none wait.
            let buttons = strip.subviews.filter { !$0.isHidden && $0 is ChromeButton }.map(\.frame.minX)
            let quiet = strip.subviews.filter {
                !$0.isHidden && !($0 is ChromeButton) && ($0 as? TextLabel)?.stringValue != shown.title
            }
            let reach = quiet.map(\.frame.maxX).max() ?? 0
            #expect(reach > 0 && reach <= (buttons.min() ?? 0), "\(kind) at \(width)")
        }
    }

    @Test("Review's notes waiting in a reconnecting pane sit at the right with Cancel; the words give way to them")
    func waitingNotes() throws {
        let strip = ExitStrip(.linkQuiet)
        strip.show(.link(.reconnecting, on: "dev-1"))
        strip.showWaiting("3 notes wait for dev-1")
        for width in stride(from: CGFloat(960), through: 240, by: -20) {
            strip.frame = NSRect(x: 0, y: 0, width: width, height: PaneMetrics.exitStripHeight)
            strip.needsLayout = true
            strip.layoutSubtreeIfNeeded()
            let shown = strip.subviews.filter { !$0.isHidden }
            let cancel = try #require(shown.first { ($0 as? ChromeButton)?.title == "Cancel" }, "Cancel at \(width)")
            let waiting = try #require(
                shown.first { ($0 as? TextLabel)?.stringValue == "3 notes wait for dev-1 · " },
                "the waiting notes at \(width)"
            )
            #expect(cancel.frame.maxX <= width && waiting.frame.maxX <= cancel.frame.minX, "at \(width)")
            if let reach = shown.filter({ $0 !== cancel && $0 !== waiting }).map(\.frame.maxX).max() {
                #expect(reach <= waiting.frame.minX, "at \(width)")
            }
        }
    }
}
