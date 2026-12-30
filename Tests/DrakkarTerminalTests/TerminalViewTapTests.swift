import AppKit
import DrakkarModel
import DrakkarTerminalRig
import DrakkarTestSupport
import Testing

@testable import DrakkarTerminal

@Suite(.hangGuard)
struct TerminalViewTapTests {
    @Test("The snapshot and the stream after it bring another terminal to the same screens, cursor and modes")
    func replay() async {
        await #expect(processExitsWith: .success) { try await Self.checkReplay() }
    }

    @Test("A reader that fell behind a flood gets the screen, over whatever its terminal showed")
    func replayAfterFlood() async {
        await #expect(processExitsWith: .success) { try await Self.checkFlood() }
    }

    @Test("A program that changes the width itself neither holds up a copy nor ends its output")
    func widthFromTheProgram() async {
        await #expect(processExitsWith: .success) { try await Self.checkWidthFromTheProgram() }
    }

    @Test("A held grid is exact at any size and stays through layout, font and window until it is given back")
    func heldGrid() async {
        await #expect(processExitsWith: .success) { try await Self.checkHeldGrid() }
    }

    @Test("A held grid lies in the top left corner of the view, a taller one with its bottom or its cursor in sight")
    func heldPlace() async {
        await #expect(processExitsWith: .success) { try await Self.checkHeldPlace() }
    }

    @Test("A click on a held grid reaches the cell under the mouse, also in one that does not fit")
    func heldClick() async {
        await #expect(processExitsWith: .success) { try await Self.checkHeldClick() }
    }

    @Test("A terminal started without a window keeps its program and screen when it gets one, and takes its size")
    func startWithoutWindow() async {
        await #expect(processExitsWith: .success) { try await Self.checkStartWithoutWindow() }
    }

    @Test("Bytes reach the program as they are, every one of them")
    func input() async {
        await #expect(processExitsWith: .success) { try await Self.checkInput() }
    }

    @Test("The copy ends after the last output of a program that exited, and with its terminal")
    func end() async {
        await #expect(processExitsWith: .success) { try await Self.checkEnd() }
    }
}

// MARK: - Replay

extension TerminalViewTapTests {
    private static let words = "relay сокет 日本語 ✅ 👨‍👩‍👧‍👦 🇯🇵 ❤️ naïve 한국어"

    private static let shell =
        (0..<60).map { row in
            "\u{1B}[3\(row % 8)m\(row)\u{1B}[0m \(words) \(String(repeating: "x", count: row * 3))\r\n"
        }.joined() + "\u{1B}]8;;https://example.com\u{1B}\\link\u{1B}]8;;\u{1B}\\ \u{1B}[?2004h$ git stats\u{8}\u{1B}[K"

    private static let agent =
        "\u{1B}[>1u\u{1B}[?1004h\u{1B}[?2004h\u{1B}[?25l"
        + (0..<12).map { frame in
            "\u{1B}[?2026h\u{1B}[H\u{1B}[48;2;30;30;\(40 + frame)m frame \(frame) \u{1B}[K\u{1B}[0m\r\n"
                + "\u{1B}[2m\u{23FA}\u{1B}[0m \(words)\u{1B}[K\u{1B}[5;1H─────\u{1B}[6;1H> prompt \(frame)\u{1B}[?2026l"
        }.joined()

    private static let fullscreen =
        "under it\r\n\u{1B}[?1049h\u{1B}[?1002h\u{1B}[?1006h\u{1B}[2J\u{1B}[3;20r\u{1B}[7m status \(words) \u{1B}[0m\u{1B}[8;4H"

    private static let leftOvers =
        "\u{1B}[?1049h\u{1B}[>31u\u{1B}[1;41m\u{1B}[?1000;1003;1006;2004;1004h\u{1B}[4h\u{1B}[5;10r"
        + "\u{1B}]8;;https://example.com/old\u{1B}\\old"

    @MainActor
    private static func state(of screen: TerminalSurfaceRig.Screen, _ scope: TerminalTap.Scope) async throws -> String {
        let tap = try #require(screen.view.openTap(from: scope))
        defer { screen.view.closeTap(tap) }
        guard case .snapshot(scope, let bytes, _) = await tap.next() else {
            Issue.record("no snapshot")
            return ""
        }
        return try #require(String(bytes: bytes, encoding: .utf8))
    }

    @MainActor
    private static func checkReplay() async throws {
        let rig = try TerminalSurfaceRig()
        for (name, sample) in [("shell", shell), ("agent", agent), ("fullscreen", fullscreen)] {
            let original = try await rig.screen()
            let copy = try await rig.screen()
            let bytes = Array(sample.utf8)
            for cut in stride(from: 0, to: bytes.count, by: bytes.count / 7 + 1) {
                for scope in [TerminalTap.Scope.scrollback, .screen] {
                    try original.show(Array(bytes[..<cut]))
                    let tap = try #require(original.view.openTap(from: scope))
                    let first = Task { await tap.next() }
                    try original.show(Array(bytes[cut...]))
                    _ = try await original.settle()
                    var stream = [try #require(await first.value)]
                    stream += try await tap.pieces(through: original.settle())
                    try copy.show(leftOvers)
                    try copy.show(stream)
                    _ = try await copy.settle()
                    let expected = try await state(of: original, scope)
                    let shown = try await state(of: copy, scope)
                    #expect(expected == shown, "\(name) cut at \(cut), \(scope)")
                }
            }
        }
    }

    @MainActor
    private static func checkWidthFromTheProgram() async throws {
        let rig = try TerminalSurfaceRig()
        let grid = TerminalGridSize(columns: 90, rows: 30)
        let original = try await rig.screen(grid)
        let copy = try await rig.screen(grid)
        let wideRow = String(repeating: "wide ", count: 24)
        try original.show("\u{1B}[?40h\u{1B}[?3h\(wideRow)\r\n")
        _ = try await original.settle()

        let tap = try #require(original.view.openTap())
        let first = try #require(await tap.next())
        guard case .snapshot(.screen, _, TerminalGridSize(columns: 132, rows: 30)) = first else {
            Issue.record("a snapshot of another size")
            return
        }
        var rest: [TerminalTap.Piece] = []
        for (mode, columns) in [("l", 80), ("h", 132)] {
            try original.show("\u{1B}[?3\(mode)\(wideRow)\r\n")
            _ = try await original.settle()
            try original.show("after")
            let pieces = try await tap.pieces(through: original.settle())
            #expect(pieces.contains(.resized(TerminalGridSize(columns: columns, rows: 30))))
            rest += pieces
        }
        try await copy.replay([first] + rest)
        _ = try await copy.settle()
        let shown = try #require(original.view.readVisibleText())
        #expect(shown.contains("after"))
        #expect(copy.view.readVisibleText() == shown)
    }

    @MainActor
    private static func checkFlood() async throws {
        let rig = try TerminalSurfaceRig()
        let original = try await rig.screen()
        let copy = try await rig.screen()
        try copy.show(leftOvers)
        let tap = try #require(original.view.openTap())
        #expect(await tap.next() != nil)
        let line = "\u{1B}[32m\(words)\u{1B}[0m \(String(repeating: "y", count: 100))\r\n"
        let chunk = String(repeating: line, count: 80)
        for _ in 0...(TerminalCopyLimits.queuedOutput * 2 / chunk.utf8.count) {
            try original.show(chunk)
            await Task.yield()
        }
        _ = try await original.settle()
        #expect(await tap.next() == .gap)
        let first = try #require(await tap.next())
        guard case .snapshot(.screen, let bytes, _) = first else {
            Issue.record("the flood is still queued")
            return
        }
        #expect(bytes.count < 1 << 16)
        let rest = try await tap.pieces(through: original.settle())
        try copy.show([first] + rest)
        _ = try await copy.settle()
        let expected = try await state(of: original, .screen)
        #expect(try await state(of: copy, .screen) == expected)
    }
}

// MARK: - Size

extension TerminalViewTapTests {
    @MainActor
    private static func checkHeldGrid() async throws {
        let rig = try TerminalSurfaceRig()
        let screen = try await rig.screen()
        let view = screen.view
        let window = rig.window(around: view, size: NSSize(width: 900, height: 600))
        let wide = try #require(view.gridSize)
        let tap = try #require(view.openTap())
        #expect(await tap.next() != nil)

        let held = TerminalGridSize(columns: 49, rows: 40)
        view.holdGrid(held)
        #expect(view.gridSize == held)
        #expect(await tap.next() == .resized(held))
        for size in [NSSize(width: 500, height: 300), NSSize(width: 1200, height: 900)] {
            view.setFrameSize(size)
            #expect(view.gridSize == held)
        }
        let since = try await tap.pieces(through: screen.settle())
        #expect(since.allSatisfy { if case .output = $0 { true } else { false } })

        let cell = view.cellSize
        view.increaseFontSize(nil)
        #expect(await eventually { view.cellSize != cell })
        #expect(view.gridSize == held)
        view.resetFontSize(nil)
        #expect(await eventually { view.cellSize == cell })
        #expect(view.gridSize == held)

        for columns in 20...300 {
            let grid = TerminalGridSize(columns: columns, rows: 5 + (columns - 20) % 196)
            view.holdGrid(grid)
            #expect(view.gridSize == grid)
            await Task.yield()
        }

        view.setFrameSize(NSSize(width: 900, height: 600))
        view.holdGrid(nil)
        #expect(view.gridSize == wide)
        #expect(view.surfaceFrame == view.bounds)
        #expect(await eventually { view.layer?.bounds.size == view.bounds.size })

        view.isHidden = true
        view.holdGrid(held)
        #expect(view.gridSize == held)
        view.holdGrid(nil)
        #expect(view.gridSize == wide)
        view.isHidden = false

        view.removeFromSuperview()
        view.holdGrid(held)
        #expect(view.gridSize == held)
        view.holdGrid(nil)
        #expect(view.gridSize == wide)
        window.close()
    }

    @MainActor
    private static func checkHeldPlace() async throws {
        let rig = try TerminalSurfaceRig()
        let screen = try await rig.screen()
        let view = screen.view
        let window = rig.window(around: view, size: NSSize(width: 900, height: 300))
        // Over the line `login` prints.
        try screen.show("\u{1B}[2J\u{1B}[H")
        _ = try await screen.settle()
        view.holdGrid(TerminalGridSize(columns: 40, rows: 5))
        #expect(view.surfaceFrame.minX == 0)
        #expect(view.surfaceFrame.maxY == 300)
        #expect(view.surfaceFrame.height < 300)

        view.holdGrid(TerminalGridSize(columns: 40, rows: 60))
        #expect(view.surfaceFrame.height > 300)
        #expect(view.surfaceFrame.maxY == 300)
        try screen.show(String(repeating: "\r\n", count: 70))
        #expect(await eventually { view.surfaceFrame.minY == 0 })
        let caret = view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        #expect(view.bounds.contains(view.convert(window.convertFromScreen(caret), from: nil).origin))
        try screen.show("\u{1B}[30;1H")
        #expect(await eventually { view.surfaceFrame.minY < 0 })
        #expect(view.surfaceFrame.maxY > 300)
        window.close()
    }

    @MainActor
    private static func checkHeldClick() async throws {
        let rig = try TerminalSurfaceRig()
        let taken = rig.folder.url.appendingPathComponent("taken")
        let view = try rig.terminal(
            running: "stty raw -echo; until [ \"$(stty size)\" = '60 40' ]; do sleep 0.01; done; "
                + "printf '\\033[?1000h\\033[?1006h\\033[60;1H\\033]2;ready\\007'; "
                + "exec cat > '\(taken.path)'"
        )
        view.start(grid: TerminalGridSize(columns: 40, rows: 60))
        #expect(await eventually { view.title == "ready" && view.cellSize.height > 0 })
        view.holdGrid(TerminalGridSize(columns: 40, rows: 60))
        let window = rig.window(around: view, size: NSSize(width: 900, height: 300))
        #expect(await eventually { view.surfaceFrame.minY == 0 })
        let cell = view.cellSize
        let padding = TerminalConfiguration.padding
        let point = NSPoint(x: padding.width + cell.width * 4.5, y: padding.height + cell.height * 2.5)
        let press = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        view.mouseDown(with: press)
        let report = "\u{1B}[<0;5;58M"
        #expect(await eventually { try String(contentsOf: taken, encoding: .utf8).contains(report) })
        window.close()
    }

    @MainActor
    private static func checkStartWithoutWindow() async throws {
        let rig = try TerminalSurfaceRig()
        let grid = TerminalGridSize(columns: 61, rows: 17)
        let screen = try await rig.screen(grid)
        let view = screen.view
        #expect(view.gridSize == grid)
        try screen.show("kept")
        _ = try await screen.settle()
        let pid = view.foregroundProcessID
        let window = rig.window(around: view, size: NSSize(width: 900, height: 600))
        #expect(view.gridSize != grid)
        #expect(view.foregroundProcessID == pid)
        #expect(view.readVisibleText()?.contains("kept") == true)
        #expect(view.surfaceLayer?.contentsScale == window.backingScaleFactor)

        let usual = try rig.terminal(running: "exec cat")
        let other = rig.window(around: usual, size: NSSize(width: 900, height: 600))
        #expect(usual.gridSize == view.gridSize)
        #expect(await eventually { usual.cellSize == view.cellSize })

        let moved = try rig.terminal(running: "exec cat")
        moved.createSurface(scale: window.backingScaleFactor == 2 ? 1 : 2)
        moved.holdGrid(grid)
        #expect(moved.gridSize == grid)
        #expect(await eventually { moved.cellSize != .zero })
        let third = rig.window(around: moved, size: NSSize(width: 900, height: 600))
        #expect(moved.surfaceLayer?.contentsScale == window.backingScaleFactor)
        #expect(moved.gridSize == grid)
        moved.holdGrid(nil)
        #expect(moved.gridSize == view.gridSize)
        for window in [window, other, third] { window.close() }
    }
}

// MARK: - Input and end

extension TerminalViewTapTests {
    @MainActor
    private static func checkInput() async throws {
        let rig = try TerminalSurfaceRig()
        let bytes = (0..<20).flatMap { _ in (0...255).map { UInt8($0) } }
        let taken = rig.folder.url.appendingPathComponent("taken")
        let view = try rig.terminal(
            running: "stty raw -echo; printf '\\033]2;ready\\007'; head -c \(bytes.count) > '\(taken.path)'; "
                + "printf '\\033]2;done\\007'; exec cat"
        )
        #expect(!view.write([0x61]))
        view.start(grid: TerminalGridSize(columns: 80, rows: 24))
        #expect(await eventually { view.title == "ready" })
        #expect(view.write(bytes))
        #expect(await eventually { view.title == "done" })
        #expect(try Array(Data(contentsOf: taken)) == bytes)
    }

    @MainActor
    private static func checkEnd() async throws {
        let rig = try TerminalSurfaceRig()
        let view = try rig.terminal(running: "printf '\\033]2;ready\\007'; read line; printf 'last words'")
        #expect(view.openTap() == nil)
        view.start(grid: TerminalGridSize(columns: 80, rows: 24))
        #expect(await eventually { view.title == "ready" })
        let tap = try #require(view.openTap())
        #expect(await tap.next() != nil)
        view.write([0x0D])
        var output: [UInt8] = []
        while let piece = await tap.next() {
            if case .output(let bytes) = piece { output += bytes }
        }
        #expect(output.contains(Array("last words".utf8)))
        let late = try #require(view.openTap())
        #expect(await late.next() != nil)
        #expect(await late.next() == nil)

        var freed: TerminalView? = try rig.terminal(running: "exec cat")
        freed?.start(grid: TerminalGridSize(columns: 80, rows: 24))
        let last = try #require(freed?.openTap())
        #expect(await last.next() != nil)
        let waiting = Task {
            while await last.next() != nil {}
            return true
        }
        freed = nil
        #expect(await waiting.value)
    }
}
