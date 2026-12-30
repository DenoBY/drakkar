import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

private final class PairedDomain: NoticeDomain {
    var hasDevices = true
    var noticeProblems: [NoticeProblem] = []
    private(set) var effects: [NoticeEffect] = []

    func canAct(on content: NoticeContent) -> Bool { true }
    func perform(_ effect: NoticeEffect) { effects.append(effect) }
    func answered(_ notice: UUID) {}
}

@MainActor
@Suite("A Mac the user left waits whether a device tells them")
struct NoticeRingsTests {
    private struct Stand {
        let hand = HandClock()
        let center: NoticeCenter
        let domain = PairedDomain()
        let window = NoticeWindow.project(UUID())
        let news = NoticeNews.host(UUID())

        @MainActor
        init(lastInput ago: Duration = UserPresence.awayAfter, isActive: Bool = true) {
            center = NoticeCenter(clock: hand.clock, sinceLastInput: { ago })
            center.domain = domain
            center.isAppActive = isActive
        }

        @MainActor
        @discardableResult
        func post(about news: NoticeNews?) -> UUID {
            center.post(
                .agent(AgentStateNotice(kind: .needsYou, agent: .claude, place: "main", body: "", ask: nil)),
                category: .needsYou,
                in: window,
                about: news
            )
        }

        @MainActor
        func pass(_ seconds: Double) {
            hand.advance(by: .milliseconds(Int(seconds * 1000)))
            center.tick()
        }
    }

    @Test("Told by a device, neither a sound nor a banner; the card is there at once", arguments: [true, false])
    func shown(isActive: Bool) {
        let stand = Stand(isActive: isActive)
        stand.post(about: stand.news)
        #expect(isActive ? stand.center.stack(in: stand.window).count == 1 : stand.center.history.count == 1)
        #expect(stand.center.missedCount == (isActive ? 0 : 1))
        stand.pass(5)
        stand.center.shownOnDevice(stand.news)
        stand.pass(3600)
        #expect(stand.domain.effects.isEmpty)
    }

    @Test("Told by none, it rings as ever after 15 seconds", arguments: [true, false])
    func notShown(isActive: Bool) {
        let stand = Stand(isActive: isActive)
        stand.post(about: stand.news)
        stand.pass(14.9)
        #expect(stand.domain.effects.isEmpty)
        stand.center.shownOnDevice(.host(UUID()))
        stand.pass(0.1)
        #expect(stand.domain.effects.count == 1)
        stand.pass(3600)
        #expect(stand.domain.effects.count == 1)
    }

    @Test("A device may be faster than the host's list")
    func shownFirst() {
        let stand = Stand()
        stand.center.shownOnDevice(stand.news)
        stand.pass(14)
        stand.post(about: stand.news)
        stand.pass(60)
        #expect(stand.domain.effects.isEmpty)
    }

    @Test("Answered meanwhile, it stays silent", arguments: [true, false])
    func answered(byUser: Bool) {
        let stand = Stand()
        let notice = stand.post(about: stand.news)
        stand.pass(5)
        if byUser { stand.center.dismiss(notice, reason: .closed) } else { stand.center.withdraw(notice) }
        stand.pass(60)
        #expect(stand.domain.effects.isEmpty)
    }

    @Test("A banner withdrawn before its time does not come")
    func withdrawnBanner() {
        let stand = Stand(isActive: false)
        stand.center.withdraw(stand.post(about: stand.news))
        stand.pass(60)
        #expect(stand.domain.effects.isEmpty)
    }

    @Test("Without a device, beside the Mac, or for news of no host it rings at once")
    func atOnce() {
        let alone = Stand()
        alone.domain.hasDevices = false
        alone.post(about: alone.news)
        #expect(alone.domain.effects.count == 1)

        let beside = Stand(lastInput: UserPresence.awayAfter - .seconds(1))
        beside.post(about: beside.news)
        #expect(beside.domain.effects.count == 1)

        let own = Stand()
        own.post(about: nil)
        #expect(own.domain.effects.count == 1)
    }
}
