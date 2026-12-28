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
            let scopes = Mutex<[TerminalTap.Scope]>([])
        }

        init(from scope: TerminalTap.Scope = .screen, answers: Bool = true) {
            let asked = Asked()
            self.asked = asked
            tap = TerminalTap(from: scope) { tap, scope in
                asked.scopes.withLock { $0.append(scope) }
                if answers { tap.give(.snapshot(scope), "screen") }
                return true
            }
        }

        var scopes: [TerminalTap.Scope] { asked.scopes.withLock { $0 } }
    }

    private static func isSnapshot(_ piece: TerminalTap.Piece?, _ scope: TerminalTap.Scope) -> Bool {
        guard case .snapshot(scope, let bytes, size) = piece else { return false }
        return bytes.suffix(6).elementsEqual("screen".utf8) && bytes.count > 6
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
        rig.tap.give(.output, "c")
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
        #expect(await eventually { rig.scopes == [.screen, .screen] })
        rig.tap.give(.snapshot(.screen), "screen", size)
        guard case .snapshot(.screen, _, size) = await first.value else {
            Issue.record("no snapshot of the new size")
            return
        }
        rig.tap.give(.output, "after")
        #expect(await rig.tap.next() == .output(Array("after".utf8)))
    }

    @Test("Output a reader does not take is dropped past the limit, and a snapshot is made once it reads again")
    func behind() async {
        let rig = Rig()
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        let chunk = String(repeating: "x", count: 1 << 16)
        for _ in 0...(TerminalTap.queueLimit >> 16) { rig.tap.give(.output, chunk) }
        #expect(rig.scopes == [.screen])
        #expect(Self.isSnapshot(await rig.tap.next(), .screen))
        #expect(rig.scopes == [.screen, .screen])
        rig.tap.give(.output, "after")
        #expect(await rig.tap.next() == .output(Array("after".utf8)))
    }

    @Test("Falling behind with the scrollback not taken yet brings the scrollback again")
    func behindOnScrollback() async {
        let rig = Rig(from: .scrollback, answers: false)
        let first = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.scrollback] })
        first.cancel()
        #expect(await first.value == nil)
        rig.tap.give(.snapshot(.scrollback), "screen")
        for _ in 0...(TerminalTap.queueLimit >> 16) {
            rig.tap.give(.output, String(repeating: "x", count: 1 << 16))
        }
        rig.tap.requestSnapshot(.screen)
        let next = Task { await rig.tap.next() }
        #expect(await eventually { rig.scopes == [.scrollback, .scrollback] })
        rig.tap.give(.snapshot(.screen), "screen")
        rig.tap.give(.snapshot(.scrollback), "screen")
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
}
