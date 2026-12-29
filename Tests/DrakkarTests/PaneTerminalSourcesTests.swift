import AppKit
import DrakkarHost
import DrakkarProtocol
import DrakkarTerminalRig
import DrakkarTestSupport
import Foundation
import Testing

@testable import Drakkar
@testable import DrakkarState
@testable import DrakkarTerminal
@testable import DrakkarUI

@Suite(.hangGuard)
struct PaneTerminalSourcesTests {
    @Test("The copy of a pane's surface keeps the contract of every terminal")
    func contract() async {
        await #expect(processExitsWith: .success) { try await Self.checkContract() }
    }

    @Test("A size held before the surface is there is its first one, and a restart puts another surface in its place")
    func surfaceThatComesLater() async {
        await #expect(processExitsWith: .success) { try await Self.checkLaterSurface() }
    }

    @Test func sessionOfNoPaneHasNoSource() {
        #expect(PaneTerminalSources().source(of: TerminalSessionID(rawValue: "t-1")) == nil)
    }
}

@MainActor
private final class Panes: PaneSurfaces {
    private let covered = CoveredTerminals(covers: TerminalCovers())
    private var views: [UUID: TerminalView] = [:]

    subscript(pane: UUID) -> TerminalView? {
        get { views[pane] }
        set {
            views[pane] = newValue
            if let newValue { covered.adopt(newValue, of: pane) }
        }
    }

    func existingTerminal(for paneID: UUID) -> TerminalView? { views[paneID] }

    func holdGrid(_ grid: TerminalGridSize?, ofPane id: UUID) {
        covered.hold(grid, of: id, in: views[id])
    }
}

@MainActor
private final class PlayedSurface: PlayedTerminal {
    nonisolated let source: any TerminalSource
    private let view: TerminalView
    private let window: NSWindow
    private let panes: Panes
    private let taken: URL
    private let device: URL
    private var pipe: FileHandle?
    private var marks = 0

    init(in rig: TerminalSurfaceRig, sources: PaneTerminalSources, panes: Panes) async throws {
        let (pane, name) = (UUID(), UUID().uuidString)
        let shown = rig.folder.url.appendingPathComponent(name)
        try #require(mkfifo(shown.path, 0o600) == 0)
        let descriptor = open(shown.path, O_RDWR | O_CLOEXEC)
        try #require(descriptor >= 0)
        pipe = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        taken = rig.folder.url.appendingPathComponent(name + "-typed")
        device = rig.folder.url.appendingPathComponent(name + "-device")
        view = try rig.terminal(
            running: "stty raw -echo; tty > '\(device.path)'; exec 3<&0; cat <&3 > '\(taken.path)' & "
                + "printf '\\033[2J\\033[H\\033]2;ready\\007'; cat '\(shown.path)'; kill $!"
        )
        window = rig.window(around: view, size: NSSize(width: 900, height: 600))
        self.panes = panes
        panes[pane] = view
        source = try #require(sources.source(of: TerminalSessionID(pane: pane.uuidString)))
        #expect(await eventually { self.view.title == "ready" && self.view.cellSize != .zero })
        await resizeWindow(TerminalSize(cols: 120, rows: 40))
        #expect(await eventually { await self.programSize() == TerminalSize(cols: 120, rows: 40) })
    }

    func print(_ text: String) async throws {
        try pipe?.write(contentsOf: Data(text.utf8))
        let isInItsPlaceInACopy = view.tap != nil
        guard !isInItsPlaceInACopy else { return }
        marks += 1
        let mark = "mark \(marks)"
        try pipe?.write(contentsOf: Data("\u{1B}]2;\(mark)\u{7}".utf8))
        #expect(await eventually { view.title == mark })
    }

    func resizeWindow(_ size: TerminalSize) async {
        let pixels = view.pixels(of: TerminalGridSize(columns: Int(size.cols), rows: Int(size.rows)))
        let scale = window.backingScaleFactor
        view.setFrameSize(NSSize(width: pixels.width / scale, height: pixels.height / scale))
    }

    func typedText() async -> String { (try? String(contentsOf: taken, encoding: .utf8)) ?? "" }

    func programSize() async -> TerminalSize {
        var size = winsize()
        let path = (try? String(contentsOf: device, encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
        let descriptor = open(path, O_RDONLY | O_NOCTTY | O_CLOEXEC)
        defer { close(descriptor) }
        guard ioctl(descriptor, TIOCGWINSZ, &size) == 0 else { return TerminalSize(cols: 0, rows: 0) }
        return TerminalSize(cols: size.ws_col, rows: size.ws_row)
    }

    func finish() async { pipe = nil }
}

extension PaneTerminalSourcesTests {
    @MainActor
    private static func checkContract() async throws {
        let rig = try TerminalSurfaceRig()
        let (sources, panes) = (PaneTerminalSources(), Panes())
        sources.panes = panes
        for contract in TerminalSourceContract.all {
            try await contract.check(PlayedSurface(in: rig, sources: sources, panes: panes))
        }
    }

    @MainActor
    private static func checkLaterSurface() async throws {
        let rig = try TerminalSurfaceRig()
        let (sources, panes, pane) = (PaneTerminalSources(), Panes(), UUID())
        let source = try #require(sources.source(of: TerminalSessionID(pane: pane.uuidString)))
        #expect(await source.openCopy() == nil)
        sources.panes = panes
        source.write(Array("dropped".utf8))
        source.hold(TerminalSize(cols: 49, rows: 20))
        #expect(await source.openCopy() == nil)

        let command = "printf '\\033]2;ready\\007'; exec cat"
        let view = try rig.terminal(running: command)
        panes[pane] = view
        let copy = try #require(await source.openCopy())
        guard case .snapshot(.screen, _, TerminalSize(cols: 49, rows: 20)) = await copy.next() else {
            Issue.record("no screen of the held size")
            return
        }
        panes[pane] = try rig.terminal(running: command)
        let next = try #require(await source.openCopy())
        #expect(panes[pane]?.gridSize == TerminalGridSize(columns: 49, rows: 20))
        copy.close()
        #expect(await copy.next() == nil)
        guard case .snapshot = await next.next() else {
            Issue.record("the copy of the new surface ended with the one before")
            return
        }
        panes[pane] = nil
        while await next.next() != nil {}
        #expect(await source.openCopy() == nil)
        source.hold(nil)
    }
}
