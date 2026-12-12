import AppKit
import DrakkarCore
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The unseen ring")
struct UnseenRingDrawingTests {
    /// The alpha drawn at `point` of `view`, in its points.
    private func alpha(of view: NSView, at point: NSPoint) throws -> CGFloat {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let flipped = view.isFlipped ? point.y : view.bounds.height - point.y
        let pixel = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(flipped * scale)))
        return pixel.alphaComponent
    }

    @Test("The ring goes round an 8-point dot past its bounds: 2 of gap, then 2 of ring, 16 across in all")
    func ringPastTheDot() throws {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        let dot = StatusDotView(.done, diameter: Metrics.dotLarge)
        dot.frame = NSRect(x: 16, y: 16, width: 8, height: 8)
        container.addSubview(dot)
        let gap = NSPoint(x: 25, y: 20)
        let ring = NSPoint(x: 27, y: 20)
        let outside = NSPoint(x: 28.75, y: 20)
        #expect(try alpha(of: container, at: ring) == 0)
        dot.unseenRing = .done
        #expect(try alpha(of: container, at: ring) > 0.9)
        #expect(try alpha(of: container, at: gap) == 0)
        #expect(try alpha(of: container, at: outside) == 0)
        #expect(try alpha(of: container, at: NSPoint(x: 20, y: 20)) > 0.9)
    }

    @Test("A status word's dot keeps its status, ringed in the unseen event's colour until it is seen")
    func statusWord() {
        let word = StatusWordView(.working)
        word.show(.waiting(agents: 0, workspaces: 1), unseen: .done)
        let dot = word.subviews.compactMap { $0 as? StatusDotView }.first
        #expect(dot?.style == AgentStatus.waiting(agents: 0, workspaces: 1).dotStyle)
        #expect(dot?.unseenRing == .done)
        word.show(.working)
        #expect(dot?.style == .working)
        #expect(dot?.showsUnseenRing == false)
    }
}

@Suite("The look of a dot under an unseen ring")
struct DotLookTests {
    private typealias Color = Theme.Color

    @Test("Without a ring every status draws its own middle")
    func noRing() {
        #expect(DotLook(.working, unseen: nil) == look(.working, Color.statusWorking, nil))
        #expect(DotLook(.workingRing, unseen: nil) == look(.workingRing, Color.statusWorking, nil))
        #expect(DotLook(.idle, unseen: nil) == look(.idle, Color.statusIdle, nil))
        #expect(DotLook(.idle, unseen: nil, idleRing: Color.statusError) == look(.idle, Color.statusError, nil))
        #expect(DotLook(.limit, unseen: nil) == look(.limit, Color.statusIdle, nil))
        #expect(DotLook(.done, unseen: nil) == look(.done, Color.statusDone, nil))
        #expect(DotLook(.waiting, unseen: nil) == look(.waiting, Color.statusWaiting, nil))
        #expect(DotLook(.error, unseen: nil) == look(.error, Color.statusError, nil))
        #expect(DotLook(.hidden, unseen: nil) == look(.hidden, nil, nil))
    }

    @Test("A calm middle under a ring of another colour keeps its shape and hue, muted; the ring is bright")
    func calmMiddleMuted() {
        #expect(DotLook(.working, unseen: .done) == look(.working, Color.statusWorkingMuted, Color.statusDone))
        #expect(DotLook(.working, unseen: .limit) == look(.working, Color.statusWorkingMuted, Color.textMuted))
        #expect(DotLook(.workingRing, unseen: .done) == look(.workingRing, Color.statusWorkingMuted, Color.statusDone))
        #expect(
            DotLook(.workingRing, unseen: .limit) == look(.workingRing, Color.statusWorkingMuted, Color.textMuted)
        )
        #expect(DotLook(.limit, unseen: .done) == look(.limit, Color.textFaint, Color.statusDone))
        #expect(DotLook(.done, unseen: .limit) == look(.done, Color.statusDoneMuted, Color.textMuted))
    }

    @Test("A ring of the middle's own colour leaves the middle as it is")
    func sameColour() {
        #expect(DotLook(.done, unseen: .done) == look(.done, Color.statusDone, Color.statusDone))
        #expect(DotLook(.limit, unseen: .limit) == look(.limit, Color.statusIdle, Color.textMuted))
        #expect(DotLook(.waiting, unseen: .waiting) == look(.waiting, Color.statusWaiting, Color.statusWaiting))
        #expect(DotLook(.error, unseen: .error) == look(.error, Color.statusError, Color.statusErrorRing))
    }

    @Test("Idle has no middle under a ring: the dot shows the event itself")
    func idleShowsTheEvent() {
        #expect(DotLook(.idle, unseen: .limit) == DotLook(.limit, unseen: .limit))
        #expect(DotLook(.idle, unseen: .done) == look(.done, Color.statusDone, Color.statusDone))
        #expect(DotLook(.idle, unseen: .error) == DotLook(.error, unseen: .error))
        #expect(DotLook(.idle, unseen: .limit, idleRing: Color.statusError) == DotLook(.limit, unseen: .limit))
    }

    @Test("Needs you and error take the whole dot: any unseen event rings it in their own colour")
    func needsYouAndErrorDominate() {
        for event in [DotStyle.done, .limit, .waiting] {
            #expect(DotLook(.waiting, unseen: event) == look(.waiting, Color.statusWaiting, Color.statusWaiting))
        }
        for event in [DotStyle.done, .limit, .waiting, .error] {
            #expect(DotLook(.error, unseen: event) == look(.error, Color.statusError, Color.statusErrorRing))
        }
    }

    @Test("Only the calm states are muted: needs you and error keep their colours under any ring")
    func mutedOnlyCalm() {
        let events: [DotStyle] = [.done, .limit, .waiting, .error]
        for middle in [DotStyle.waiting, .error] {
            for event in events {
                #expect(DotLook(middle, unseen: event).middleColor == middle.fill)
            }
        }
        for middle in [DotStyle.working, .workingRing, .done, .limit] {
            let own = DotLook(middle, unseen: nil).middleColor
            let muted = events.filter { DotLook(middle, unseen: $0).middleColor != own }
            #expect(muted == events.filter { $0.fill != middle.fill })
        }
    }

    private func look(_ middle: DotStyle, _ color: RGBA?, _ ring: RGBA?) -> DotLook {
        var look = DotLook(middle, unseen: nil)
        look.middleColor = color
        look.ring = ring
        return look
    }
}

@Suite("The tooltip of a status dot")
struct DotTipTests {
    @Test("The status in words, then the event the user has not seen")
    func words() {
        #expect(AgentStatus.working.dotTip(unseen: nil) == "working")
        #expect(AgentStatus.needsYou.dotTip(unseen: nil) == "needs you")
        #expect(AgentStatus.waiting(agents: 0).dotTip(unseen: .done) == "waiting · not seen: done")
        #expect(AgentStatus.idle.dotTip(unseen: .limit(resetsAt: nil)) == "idle · not seen: limit")
        #expect(AgentStatus.error.dotTip(unseen: .needsYou) == "error · not seen: needs you")
        #expect(
            AgentStatus.waiting(agents: 0, workspaces: 1).dotTip(unseen: .done)
                == "waiting · 1 workspace · not seen: done"
        )
        #expect(AgentStatus.limit(resetsAt: nil).dotTip(word: "limit · 20:20", unseen: nil) == "limit · 20:20")
    }
}
