import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Where the Scratch window opens", .timeLimit(.minutes(2)))
struct ScratchWindowFrameTests {
    private let laptop = NSRect(x: 0, y: 0, width: 1512, height: 944)
    private let external = NSRect(x: 1512, y: -200, width: 2560, height: 1415)

    @Test("Until the user moves it, it opens 760 by 520 in the middle of the screen in front")
    func defaultFrame() {
        let frame = ScratchWindowFrame.opening(saved: nil, screens: [laptop, external], preferred: external)
        #expect(frame.size == NSSize(width: 760, height: 520))
        #expect(frame.midX == external.midX)
        #expect(abs(frame.midY - external.midY) <= 1)
    }

    @Test("Without a screen in front it opens on the first one")
    func defaultOnFirstScreen() {
        let frame = ScratchWindowFrame.opening(saved: nil, screens: [laptop, external])
        #expect(laptop.contains(frame))
    }

    @Test("Where the user left it, it opens: on another monitor too, and partly off the screen")
    func keepsWhatIsReachable() {
        let onExternal = NSRect(x: 2000, y: 100, width: 900, height: 600)
        #expect(ScratchWindowFrame.opening(saved: onExternal, screens: [laptop, external]) == onExternal)

        let leftOfScreen = NSRect(x: -300, y: 200, width: 760, height: 520)
        #expect(ScratchWindowFrame.opening(saved: leftOfScreen, screens: [laptop]) == leftOfScreen)
    }

    @Test("A frame on a monitor that is gone comes back to the screen in front at its size")
    func monitorGone() {
        let onExternal = NSRect(x: 2000, y: 100, width: 900, height: 600)
        let frame = ScratchWindowFrame.opening(saved: onExternal, screens: [laptop], preferred: laptop)
        #expect(frame.size == onExternal.size)
        #expect(laptop.contains(frame))
    }

    @Test("A frame whose top strip no screen shows comes back: there is nothing to drag it by")
    func topStripOffScreen() {
        let below = NSRect(x: 200, y: -600, width: 760, height: 520)
        #expect(laptop.contains(ScratchWindowFrame.opening(saved: below, screens: [laptop])))
        let barelyAtTheEdge = NSRect(x: laptop.maxX - 40, y: 200, width: 760, height: 520)
        #expect(laptop.contains(ScratchWindowFrame.opening(saved: barelyAtTheEdge, screens: [laptop])))
    }

    @Test("A frame larger than the screen left shrinks to fit and moves inside it")
    func largerThanTheScreen() {
        let large = NSRect(x: 100, y: 100, width: 2000, height: 1200)
        let frame = ScratchWindowFrame.opening(saved: large, screens: [laptop], preferred: laptop)
        #expect(frame.size == laptop.size)
        #expect(laptop.contains(frame))
    }

    @Test("A frame on a gone monitor, larger than the screen left, comes back at the size that fits")
    func largerAndGone() {
        let large = NSRect(x: 2000, y: 0, width: 2000, height: 1200)
        let frame = ScratchWindowFrame.opening(saved: large, screens: [laptop], preferred: laptop)
        #expect(frame.size == laptop.size)
        #expect(laptop.contains(frame))
    }

    @Test("It never opens below the minimum size")
    func minimum() {
        let small = NSRect(x: 100, y: 100, width: 200, height: 100)
        let frame = ScratchWindowFrame.opening(saved: small, screens: [laptop])
        #expect(frame.size == ScratchWindowFrame.minimumSize)
        #expect(frame.origin == small.origin)

        let tiny = NSRect(x: 0, y: 0, width: 400, height: 200)
        let onTiny = ScratchWindowFrame.opening(saved: NSRect(x: 5000, y: 0, width: 760, height: 520), screens: [tiny])
        #expect(onTiny.size == ScratchWindowFrame.minimumSize)
    }

    @Test("With no screen known it still has a size to open at")
    func noScreens() {
        #expect(ScratchWindowFrame.opening(saved: nil, screens: []).size == ScratchWindowFrame.defaultSize)
    }

    @Test("The default and the minimum are the sizes of the window")
    func sizes() {
        #expect(ScratchWindowFrame.defaultSize == NSSize(width: 760, height: 520))
        #expect(ScratchWindowFrame.minimumSize == NSSize(width: 460, height: 240))
    }

    @Test("It stands over project windows and Welcome, and comes down for other apps, Settings and a file panel")
    func level() {
        #expect(ScratchWindowLevel.wanted(isAppActive: true, keyWindow: .workingWindow) == .floating)
        #expect(ScratchWindowLevel.wanted(isAppActive: true, keyWindow: .nothing) == .floating)
        #expect(ScratchWindowLevel.wanted(isAppActive: true, keyWindow: .other) == .normal)
        #expect(ScratchWindowLevel.wanted(isAppActive: false, keyWindow: .workingWindow) == .normal)
        #expect(ScratchWindowLevel.wanted(isAppActive: false, keyWindow: .nothing) == .normal)
    }

    @Test("Zoom, Minimize and Enter Full Screen are off in its window, and other commands stay")
    func menuItems() {
        let window = ScratchWindow(
            contentRect: NSRect(origin: .zero, size: ScratchWindowFrame.defaultSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        func item(_ action: Selector) -> NSMenuItem { NSMenuItem(title: "", action: action, keyEquivalent: "") }
        #expect(!window.validateMenuItem(item(#selector(NSWindow.toggleFullScreen(_:)))))
        #expect(!window.validateMenuItem(item(#selector(NSWindow.performZoom(_:)))))
        #expect(!window.validateMenuItem(item(#selector(NSWindow.performMiniaturize(_:)))))
        #expect(window.validateMenuItem(item(#selector(NSWindow.performClose(_:)))))
    }
}

@MainActor
@Suite("The strip under an agent that exited")
struct ScratchExitStripFitTests {
    private func fit(room: CGFloat) -> ScratchExitStrip.Fit {
        ScratchExitStrip.Fit(room: room, note: 150, detail: 110, key: 80)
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
        let quiet = ScratchExitStrip.Fit(room: 230, note: 150, detail: 0, key: 80)
        #expect(quiet.showsNote && quiet.showsKey)
    }
}
