import AppKit
import DrakkarTerminalRig
import DrakkarTestSupport
import Testing

@testable import DrakkarTerminal

@Suite(.hangGuard)
struct TerminalCoverTests {
    @Test("Keys, text and pastes at a covered terminal stay from its program, with what is left of them after it")
    func keys() async {
        await #expect(processExitsWith: .success) { try await Self.checkKeys() }
    }

    @Test("A key alone takes a covered terminal back, a modifier or a shortcut of the app does not")
    func takingBack() async {
        await #expect(processExitsWith: .success) { try await Self.checkTakingBack() }
    }

    @Test("What Drakkar types reaches the program under a cover, what was being composed comes once it is gone")
    func text() async {
        await #expect(processExitsWith: .success) { try await Self.checkText() }
    }

    @Test("A size given back is waited for until the program has drawn in it, or as long as a wait goes")
    func redraw() async {
        await #expect(processExitsWith: .success) { try await Self.checkRedraw() }
    }
}

extension TerminalCoverTests {
    @MainActor
    private struct Recorder {
        let view: TerminalView
        let window: NSWindow
        private let taken: URL
        private let rig: TerminalSurfaceRig

        init(_ rig: TerminalSurfaceRig) async throws {
            let taken = rig.folder.url.appendingPathComponent(UUID().uuidString)
            self.taken = taken
            self.rig = rig
            let view = try rig.terminal(
                running: "stty raw -echo; printf '\\033[>31u\\033[?1003h\\033[?1006h\\033]2;ready\\007'; "
                    + "exec cat > '\(taken.path)'"
            )
            self.view = view
            window = rig.window(around: view, size: NSSize(width: 900, height: 600))
            #expect(await eventually { view.title == "ready" })
            window.makeFirstResponder(view)
            view.pasteboard = NSPasteboard.withUniqueName()
        }

        var text: String { (try? String(contentsOf: taken, encoding: .utf8)) ?? "" }

        func typed() async -> String {
            let before = text
            view.write(Array("|".utf8))
            let isTaken = await eventually { text.hasSuffix("|") && text != before }
            #expect(isTaken, "\(before.debugDescription), then \(text.debugDescription)")
            return text
        }

        func key(
            _ type: NSEvent.EventType,
            _ characters: String,
            _ code: UInt16,
            _ flags: NSEvent.ModifierFlags = [],
            isRepeat: Bool = false
        ) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: type == .flagsChanged ? "" : characters,
                    charactersIgnoringModifiers: type == .flagsChanged ? "" : characters,
                    isARepeat: isRepeat,
                    keyCode: code
                )
            )
        }
    }

    private static let a: UInt16 = 0x00
    private static let b: UInt16 = 0x0B
    private static let shiftKey: UInt16 = 0x38

    @MainActor
    private static func checkKeys() async throws {
        let recorder = try await Recorder(TerminalSurfaceRig())
        let view = recorder.view
        view.keyDown(with: try recorder.key(.keyDown, "b", b))
        let before = await recorder.typed()
        #expect(before.contains("98"))

        view.onCoveredPress = {}
        view.keyDown(with: try recorder.key(.keyDown, "b", b, isRepeat: true))
        view.flagsChanged(with: try recorder.key(.flagsChanged, "", shiftKey, .shift))
        view.keyDown(with: try recorder.key(.keyDown, "a", a))
        view.keyDown(with: try recorder.key(.keyDown, "a", a, isRepeat: true))
        view.pasteboard.setString("pasted", forType: .string)
        view.paste(nil)
        #expect(!view.performKeyEquivalent(with: try recorder.key(.keyDown, "v", 0x09, .command)))
        #expect(
            !view.validateMenuItem(NSMenuItem(title: "", action: #selector(TerminalView.paste(_:)), keyEquivalent: ""))
        )
        view.setMarkedText("é", selectedRange: NSRange(), replacementRange: NSRange())
        #expect(!view.hasMarkedText())
        #expect(await recorder.typed() == before + "|")

        view.onCoveredPress = nil
        view.keyDown(with: try recorder.key(.keyDown, "a", a, isRepeat: true))
        view.keyUp(with: try recorder.key(.keyUp, "a", a))
        view.flagsChanged(with: try recorder.key(.flagsChanged, "", shiftKey))
        #expect(await recorder.typed() == before + "||")

        view.keyDown(with: try recorder.key(.keyDown, "a", a))
        view.keyUp(with: try recorder.key(.keyUp, "a", a))
        let after = await recorder.typed().dropFirst(before.count + 2)
        #expect(after.contains("97"))
        #expect(after.contains(":3u"))
        recorder.window.close()
    }

    @MainActor
    private static func checkTakingBack() async throws {
        let recorder = try await Recorder(TerminalSurfaceRig())
        let view = recorder.view
        var presses = 0
        view.onCoveredPress = { presses += 1 }
        for (code, flag) in [
            (shiftKey, NSEvent.ModifierFlags.shift), (0x3B, .control), (0x3A, .option), (0x3F, .function),
        ] {
            view.flagsChanged(with: try recorder.key(.flagsChanged, "", code, flag))
            view.flagsChanged(with: try recorder.key(.flagsChanged, "", code))
        }
        view.keyDown(with: try recorder.key(.keyDown, "w", 0x0D, .command))
        #expect(!view.performKeyEquivalent(with: try recorder.key(.keyDown, "t", 0x11, .command)))
        #expect(!view.performKeyEquivalent(with: try recorder.key(.keyDown, "c", 0x08, .control)))
        #expect(presses == 0)

        let taking = [
            try recorder.key(.keyDown, "\u{3}", 0x08, .control), try recorder.key(.keyDown, "\u{1B}", 0x35),
            try recorder.key(.keyDown, "\r", 0x24), try recorder.key(.keyDown, "\u{444}", a),
            try recorder.key(.keyDown, "\u{301}", 0x0E, .option),
        ]
        for (number, key) in taking.enumerated() {
            view.keyDown(with: key)
            #expect(presses == number + 1)
        }
        #expect(view.performKeyEquivalent(with: try recorder.key(.keyDown, "\r", 0x24, .control)))
        #expect(presses == taking.count + 1)
        #expect(await recorder.typed() == "|")
        recorder.window.close()
    }

    @MainActor
    private static func checkText() async throws {
        let rig = try TerminalSurfaceRig()
        let recorder = try await Recorder(rig)
        let view = recorder.view
        var presses = 0
        view.setMarkedText("n", selectedRange: NSRange(), replacementRange: NSRange())
        view.onCoveredPress = { presses += 1 }
        view.sendText("prompt")
        #expect(view.coverTakes(typed: "\u{4F60}", endsComposition: true))
        #expect(presses == 0)
        #expect(view.coverTakes(typed: "\u{1F600}", endsComposition: false))
        #expect(presses == 1)
        let covered = await recorder.typed()
        #expect(covered == "prompt|")
        view.onCoveredPress = nil
        let after = await recorder.typed().dropFirst(covered.count)
        #expect(after.contains("\u{4F60}") || after.contains("20320"))
        #expect(!after.contains("\u{1F600}") && !after.contains("128512"))
        recorder.window.close()
    }

    @MainActor
    private static func checkRedraw() async throws {
        let rig = try TerminalSurfaceRig()
        rig.app.drawsCoveredWindows = true
        let held = TerminalGridSize(columns: 49, rows: 20)
        let drawing = try rig.terminal(
            running: "trap 'printf \"drawn $(stty size)\"; printf \"\\033]2;$(stty size)\\007\"' WINCH; "
                + "printf '\\033]2;ready\\007'; while :; do sleep 0.02; done"
        )
        let window = rig.window(around: drawing, size: NSSize(width: 900, height: 600))
        window.orderBack(nil)
        #expect(await eventually { drawing.title == "ready" })
        let wide = try #require(drawing.gridSize)
        drawing.elsewhere.redrawLimit = .seconds(60)
        drawing.holdGrid(held)
        #expect(await eventually { drawing.title == "20 49" })
        let copy = try #require(drawing.openTap())
        let released = ContinuousClock.now
        drawing.holdGrid(nil)
        #expect(drawing.elsewhere.areCopiesRead)
        await drawing.redrawn()
        #expect(.now - released < .seconds(60))
        #expect(drawing.title == "\(wide.rows) \(wide.columns)")
        #expect(drawing.readVisibleText()?.contains("drawn \(wide.rows) \(wide.columns)") == true)
        #expect(await copy.next() != nil)
        #expect(drawing.elsewhere.areCopiesRead)
        drawing.closeTap(copy)
        #expect(!drawing.elsewhere.areCopiesRead)

        drawing.holdGrid(wide)
        drawing.holdGrid(nil)
        await drawing.redrawn()
        #expect(!drawing.elsewhere.areCopiesRead)
        window.close()

        let silent = try rig.terminal(running: "printf '\\033]2;ready\\007'; exec cat")
        let other = rig.window(around: silent, size: NSSize(width: 900, height: 600))
        #expect(await eventually { silent.title == "ready" })
        silent.elsewhere.redrawLimit = .milliseconds(300)
        silent.holdGrid(held)
        let start = ContinuousClock.now
        silent.holdGrid(nil)
        await silent.redrawn()
        #expect(.now - start >= .milliseconds(300))
        #expect(!silent.elsewhere.areCopiesRead)
        silent.expectRedraw()
        #expect(silent.elsewhere.areCopiesRead)
        await silent.redrawn()
        #expect(!silent.elsewhere.areCopiesRead)
        other.close()
    }
}
