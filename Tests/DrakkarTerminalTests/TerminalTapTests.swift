import DrakkarModel
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarTerminal

@Suite(.hangGuard)
struct TerminalTapTests {
    private static let size = TerminalGridSize(columns: 80, rows: 24)

    private struct Rig {
        let tap: TerminalTap
        let asked: Asked

        final class Asked: Sendable {
            let all = Mutex<[TerminalTap.Ask]>([])
        }

        init(from scope: TerminalTap.Scope = .screen, answers: Bool = true, answersMore: Bool = true) {
            let asked = Asked()
            self.asked = asked
            tap = TerminalTap(from: scope) { tap, ask in
                asked.all.withLock { $0.append(ask) }
                if answers, case .snapshot(let scope) = ask { tap.give(.snapshot(scope), "screen") }
                return answersMore || ask != .moreScrollback
            }
        }

        var scopes: [TerminalTap.Scope] {
            asks.compactMap { if case .snapshot(let scope) = $0 { scope } else { nil } }
        }

        var asks: [TerminalTap.Ask] { asked.all.withLock { $0 } }

        func beginsGathering(_ screens: String = "screen") {
            tap.give(.partBeforeScrollback, "start ")
            tap.give(.snapshot(.scrollback), screens)
        }
    }

    private static func isSnapshot(_ piece: TerminalTap.Piece?, _ scope: TerminalTap.Scope) -> Bool {
        guard case .snapshot(scope, let bytes, size) = piece else { return false }
        return bytes.suffix(6).elementsEqual("screen".utf8) && bytes.count > 6
    }

    private static func text(_ piece: TerminalTap.Piece?) -> String? {
        guard case .snapshot(.scrollback, let bytes, _) = piece else { return nil }
        return String(bytes: bytes.dropFirst(TerminalReset.whole.count), encoding: .utf8)
    }

    @Test("A reader gets the snapshot, then what came after it: output joined, only the last of several sizes")
    func order() async {
        let rig = Rig(answers: false)
        rig.tap.give(.output, "before")
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.screen] })
        rig.tap.give(.output, "still before")
        rig.tap.give(.snapshot(.screen), "screen")
        rig.tap.give(.output, "a")
        rig.tap.give(.output, "b")
        rig.tap.give(.resized, "", TerminalGridSize(columns: 50, rows: 24))
        rig.tap.give(.resized, "", TerminalGridSize(columns: 40, rows: 24))
        rig.tap.give(.output, "c", TerminalGridSize(columns: 40, rows: 24))
        #expect(Self.isSnapshot(await first.value, .screen))
        #expect(await rig.tap.next() == .output(Array("ab".utf8)))
        #expect(await rig.tap.next() == .resized(TerminalGridSize(columns: 40, rows: 24)))
        #expect(await rig.tap.next() == .output(Array("c".utf8)))
        #expect(rig.scopes == [.screen])
    }

    @Test("A snapshot of the size the terminal is about to leave gives way to one of its new size")
    func snapshotBeforeTheNewSize() async {
        let rig = Rig(answers: false)
        let size = TerminalGridSize(columns: 40, rows: 24)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.screen] })
        rig.tap.expectNewSize(size)
        rig.tap.give(.snapshot(.screen), "screen")
        rig.tap.give(.output, "before")
        rig.tap.give(.resized, "", size)
        #expect(await eventually { rig.scopes.count > 1 })
        rig.tap.give(.snapshot(.screen), "screen", size)
        guard case .snapshot(.screen, _, size) = await first.value else {
            Issue.record("no snapshot of the new size")
            return
        }
        rig.tap.give(.output, "after", size)
        #expect(await rig.tap.next() == .output(Array("after".utf8)))
    }

    @Test("A size that never comes is waited for a few times, then the snapshot is taken as it is")
    func snapshotWithoutTheNewSize() async {
        let rig = Rig()
        rig.tap.expectNewSize(TerminalGridSize(columns: 40, rows: 24))
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        #expect(rig.scopes.count == TerminalTap.newSizeWaitLimit + 1)
        rig.tap.give(.output, "after")
        #expect(await rig.tap.next() == .output(Array("after".utf8)))
        rig.tap.requestSnapshot(.screen)
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        #expect(rig.scopes.count == TerminalTap.newSizeWaitLimit + 2)
    }

    @Test("Output that changes the size of the terminal is followed by the new size")
    func sizeFromTheProgram() async {
        let rig = Rig()
        let size = TerminalGridSize(columns: 132, rows: 24)
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        rig.tap.give(.output, "wide", size)
        rig.tap.give(.output, "still", size)
        #expect(await rig.tap.next() == .output(Array("wide".utf8)))
        #expect(await rig.tap.next() == .resized(size))
        #expect(await rig.tap.next() == .output(Array("still".utf8)))
    }

    @Test("Output a reader does not take is dropped past the limit, and a snapshot is made once it reads again")
    func behind() async {
        let rig = Rig()
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        rig.tap.flood()
        #expect(rig.scopes == [.screen])
        #expect(await rig.tap.next() == .gap)
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        #expect(rig.scopes == [.screen, .screen])
        rig.tap.give(.output, "after")
        #expect(await rig.tap.next() == .output(Array("after".utf8)))
    }

    @Test(
        "A snapshot asked for drops nothing: it stands between what was written before it and after",
        arguments: [TerminalTap.Scope.screen, .tail(rows: 24), .scrollback]
    )
    func inItsPlace(scope: TerminalTap.Scope) async {
        let rig = Rig(answers: false)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.screen] })
        rig.tap.give(.snapshot(.screen), "screen")
        #expect(Self.isSnapshot(await first.value, .screen))
        rig.tap.give(.output, "a")
        rig.tap.requestSnapshot(scope)
        #expect(await rig.tap.next() == .output(Array("a".utf8)))
        #expect(rig.scopes == [.screen, scope])
        rig.tap.give(.output, "b")
        if scope == .screen {
            rig.tap.give(.snapshot(.screen), "screen")
        } else {
            rig.beginsGathering()
            rig.tap.give(.olderScrollback, "")
        }
        rig.tap.give(.output, "c")
        #expect(await rig.tap.next() == .output(Array("b".utf8)))
        #expect(Self.isSnapshot(await rig.tap.next(), scope == .screen ? .screen : .scrollback))
        #expect(await rig.tap.next() == .output(Array("c".utf8)))
    }

    @Test("A tail ends with the part that fills it, says so, and more is asked for anew")
    func tail() async {
        // 12 rows of 80 columns come in a part.
        let rig = Rig(from: .tail(rows: 24), answers: false)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.asks == [.snapshot(.tail(rows: 24))] })
        rig.beginsGathering()
        rig.tap.give(.olderScrollback, "third ")
        rig.tap.requestSnapshot(.tail(rows: 60))
        rig.tap.give(.olderScrollback, "second ")
        rig.tap.give(.olderScrollback, "first ")
        guard case .snapshot(.tail(rows: 24), let bytes, _) = await first.value else {
            Issue.record("no tail")
            return
        }
        #expect(bytes == TerminalReset.whole + Array("start second third screen".utf8))
        let next = Task { await rig.tap.next() }
        #expect(await eventually { rig.asks.last == .snapshot(.tail(rows: 60)) })
        rig.beginsGathering()
        rig.tap.give(.olderScrollback, "all ")
        rig.tap.give(.olderScrollback, "")
        #expect(Self.text(await next.value) == "start all screen")
    }

    @Test("The scrollback comes in parts, the newest rows first, and goes to the reader as one, then the output after")
    func gather() async {
        let rig = Rig(from: .scrollback, answers: false)
        rig.beginsGathering("for the reader before")
        rig.tap.give(.olderScrollback, "")
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.asks == [.snapshot(.scrollback)] })
        rig.beginsGathering()
        rig.tap.give(.olderScrollback, "third ")
        rig.tap.give(.output, "after")
        rig.tap.give(.olderScrollback, "second ")
        #expect(await eventually { rig.asks.last == .moreScrollback })
        rig.tap.requestSnapshot(.screen)
        rig.tap.give(.olderScrollback, "first ")
        rig.tap.give(.olderScrollback, "")
        rig.tap.give(.olderScrollback, "stray ")
        #expect(Self.text(await first.value) == "start first second third screen")
        #expect(await rig.tap.next() == .output(Array("after".utf8)))
        #expect(rig.scopes == [.scrollback])
    }

    @Test(
        "A gathering a new size or a flood breaks into starts over, three times at most, then ends with what it has",
        arguments: [true, false]
    )
    func gatherAgain(isResized: Bool) async {
        let rig = Rig(from: .scrollback, answers: false)
        let first = Task {
            var piece = await rig.tap.next()
            while piece == .gap { piece = await rig.tap.next() }
            return piece
        }
        let size = TerminalGridSize(columns: 80, rows: 30)
        for time in 0...TerminalTap.gatherRestartLimit {
            #expect(await eventually { rig.scopes.count == time + 1 })
            rig.beginsGathering("screen \(time)")
            rig.tap.give(.olderScrollback, "rows \(time) ")
            if isResized { rig.tap.give(.resized, "", size) } else { rig.tap.flood() }
            if time < TerminalTap.gatherRestartLimit { rig.tap.give(.olderScrollback, "stray ") }
        }
        if !isResized {
            rig.tap.give(.olderScrollback, "older ")
            rig.tap.give(.olderScrollback, "")
        }
        let older = isResized ? "" : "older "
        #expect(Self.text(await first.value) == "start \(older)rows 3 screen 3")
        if isResized {
            #expect(await rig.tap.next() == .resized(size))
        } else {
            #expect(await rig.tap.next() == .gap)
            let next = Task { await rig.tap.next() }
            #expect(await eventually { rig.scopes.last == .screen })
            rig.tap.give(.snapshot(.screen), "screen")
            #expect(Self.isSnapshot(await next.value, .screen))
        }
    }

    @Test("A copy closed while its scrollback is gathered ends and keeps nothing")
    func closeWhileGathering() async {
        let rig = Rig(from: .scrollback, answers: false)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.scrollback] })
        rig.beginsGathering()
        rig.tap.give(.output, "after")
        rig.tap.close()
        rig.tap.give(.olderScrollback, "rows")
        rig.tap.give(.output, "more")
        #expect(await first.value == nil)
        #expect(await rig.tap.next() == nil)
    }

    @Test("A terminal gone while its scrollback is gathered leaves a shorter one, then the last output")
    func terminalGoneWhileGathering() async {
        let rig = Rig(from: .scrollback, answers: false, answersMore: false)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.scrollback] })
        rig.beginsGathering()
        rig.tap.give(.olderScrollback, "rows ")
        rig.tap.give(.output, "last")
        rig.tap.finish()
        #expect(Self.text(await first.value) == "start rows screen")
        #expect(await rig.tap.next() == .output(Array("last".utf8)))
        #expect(await rig.tap.next() == nil)
    }

    @Test("Falling behind with the scrollback not taken yet brings the scrollback again")
    func behindOnScrollback() async {
        let rig = Rig(from: .scrollback, answers: false)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.scrollback] })
        first.cancel()
        #expect(await first.value == nil)
        rig.beginsGathering()
        rig.tap.give(.olderScrollback, "")
        rig.tap.flood()
        rig.tap.requestSnapshot(.screen)
        #expect(await rig.tap.next() == .gap)
        let next = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.scrollback, .scrollback] })
        rig.tap.give(.snapshot(.screen), "screen")
        rig.beginsGathering()
        rig.tap.give(.olderScrollback, "")
        #expect(Self.isSnapshot(await next.value, .scrollback))
    }

    @Test("The end comes after all that was queued, and at once for a reader that waits")
    func end() async {
        let rig = Rig()
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        rig.tap.give(.output, "last")
        rig.tap.finish()
        rig.tap.give(.output, "too late")
        #expect(await rig.tap.next() == .output(Array("last".utf8)))
        #expect(await rig.tap.next() == nil)

        let waiting = Rig()
        #expect(Self.isSnapshot(await waiting.tap.next(), .screen))
        let next = Task { await waiting.tap.next() }
        waiting.tap.finish()
        #expect(await next.value == nil)
    }

    @Test("A snapshot libghostty fails to make ends the copy")
    func failedSnapshot() async {
        let rig = Rig(answers: false)
        let next = Task { await rig.tap.next() }
        #expect(await eventually { !rig.scopes.isEmpty })
        rig.tap.give(.snapshot(.screen), "")
        #expect(await next.value == nil)
        #expect(await rig.tap.next() == nil)
    }

    @Test("A flood is handed out 256 KiB per 8 ms, small output at once")
    func pace() {
        var pace = TerminalTapPace()
        let start = ContinuousClock.now + .seconds(1)
        let piece = TerminalTap.paceBytes / 2
        let results = [
            pace.take(piece, at: start),
            pace.take(piece, at: start),
            pace.take(1, at: start),
            pace.take(piece, at: start + .milliseconds(8)),
            // A long snapshot goes whole and is made up for after it.
            pace.take(TerminalTap.paceBytes * 3, at: start + .milliseconds(16)),
            pace.take(1, at: start + .milliseconds(17)),
            pace.take(1, at: start + .milliseconds(40)),
        ]
        #expect(results == [nil, nil, start + .milliseconds(8), nil, nil, start + .milliseconds(40), nil])
    }
}

extension TerminalTap {
    fileprivate func give(
        _ event: Event,
        _ text: String,
        _ size: TerminalGridSize = TerminalGridSize(columns: 80, rows: 24)
    ) {
        Array(text.utf8).withUnsafeBufferPointer { receive(event, $0, size) }
    }

    fileprivate func flood() {
        let chunk = String(repeating: "x", count: 1 << 16)
        for _ in 0...(TerminalCopyLimits.queuedOutput >> 16) { give(.output, chunk) }
    }
}
