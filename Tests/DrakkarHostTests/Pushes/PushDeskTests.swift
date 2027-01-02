import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

private let phone = HostEngine.DeviceID(rawValue: "phone")
private let everything = PushSettings(needsMe: true, done: true, automation: true, onlyAway: true)

private struct DeskStand {
    var desk: PushDesk
    var now = ContinuousClock.now
    var date = Timestamp(rawValue: 1_800_000_000_000)
    var notNow: Set<String> = []
    var never: Set<String> = []
    private var numbers: [String: ChannelNumber] = [:]

    init(_ settings: PushSettings? = everything, devices: [HostEngine.DeviceID: PushDesk.Device] = [:]) {
        desk = PushDesk(devices: devices, startedAt: now) { .random(SwiftCryptography()) }
        if let settings { _ = desk.set(settings, of: phone, at: date) }
        desk.connected(phone)
        pass(30)
    }

    mutating func pass(_ seconds: Double) {
        now += .seconds(seconds)
        date = Timestamp(rawValue: date.rawValue + Int64(seconds * 1000))
    }

    mutating func come(_ key: String, _ category: PushDesk.Category = .needsMe, waits: Bool = true) {
        let notice = HostNotice(at: date, kind: .done, subject: key)
        let item = PushDesk.Item(
            key: key,
            source: .notice(notice),
            category: category,
            waits: waits,
            at: date,
            came: now
        )
        desk.open(item, at: now)
    }

    mutating func setupWaits(_ setup: SetupOfWorkspace) {
        desk.open(PushDesk.Item(setup, date: date, at: now), at: now)
    }

    mutating func go(_ key: String) { desk.close(key, at: now) }

    mutating func touch(ago: Double = 0) { desk.userSeen(at: now - .seconds(ago)) }

    /// What goes now: keys, those withdrawn with a minus.
    mutating func due(answering result: PushReply.Result? = .sent) -> [String] {
        let pushes = desk.due(at: now, date: date) { [notNow, never] item in
            if never.contains(item.key) { return .never }
            return notNow.contains(item.key) ? .notNow : .tell
        }
        return pushes.flatMap { push -> [String] in
            switch push.act {
            case .show(let item):
                numbers[item.key] = push.number
                if let result { reply(result, to: item.key) }
                return [item.key]
            case .withdraw(let keys): return keys.map { "-" + $0 }
            }
        }
    }

    mutating func reply(_ result: PushReply.Result, to key: String) {
        guard let number = numbers[key] else { return }
        _ = desk.replied(PushReply(channel: number, result: result), to: phone, at: now)
    }

    /// Looks each time the desk asked to, until `seconds` passed.
    mutating func run(_ seconds: Double, answering result: PushReply.Result? = .sent) -> [String] {
        let end = now + .seconds(seconds)
        var told = due(answering: result)
        while let next = desk.next, next <= end {
            pass((next - now) / .seconds(1))
            told += due(answering: result)
        }
        pass((end - now) / .seconds(1))
        return told
    }
}

struct PushDeskTests {
    @Test func aQuestionGoesOnceItSettled() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.due().isEmpty)
        stand.pass(1.5)
        #expect(stand.due().isEmpty)
        stand.pass(0.5)
        #expect(stand.due() == ["ask:1"])
        #expect(stand.run(3600).isEmpty)
    }

    @Test func aSecondQuestionOfTheAgentGoesToo() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(5) == ["ask:1"])
        stand.come("ask:2")
        #expect(stand.run(5) == ["ask:2"])
    }

    @Test func whyAPushGoesOrNotIsToldOnce() {
        func lines(_ stand: inout DeskStand) -> [String] {
            stand.desk.takeDecisions().map { $0.line.replacing(/, device [0-9a-f]{4}/, with: "") }
        }
        var stand = DeskStand()
        stand.touch()
        stand.come("a")
        _ = stand.run(5)
        stand.touch()
        _ = stand.run(5)
        #expect(lines(&stand) == ["No push (notice, needsMe): the user is at a Mac"])
        _ = stand.run(600)
        #expect(lines(&stand) == ["A push goes (notice, needsMe)"])
        _ = stand.run(600)
        #expect(lines(&stand).isEmpty)

        stand.desk.disconnected(phone, at: stand.now)
        stand.come("b", .done, waits: false)
        _ = stand.run(5)
        stand.pass(5)
        _ = stand.due()
        #expect(lines(&stand) == ["No push (notice, done): the device's line is closed"])
        let withoutDone = PushSettings(needsMe: true, done: false, automation: true, onlyAway: true)
        _ = stand.desk.set(withoutDone, of: phone, at: stand.date)
        _ = stand.due()
        #expect(lines(&stand) == ["No push (notice, done): turned off on the device"])
    }

    @Test func eachDeviceHasAMarkOfItsOwnInTheLines() {
        let tablet = HostEngine.DeviceID(rawValue: "tablet")
        var stand = DeskStand()
        _ = stand.desk.set(everything, of: tablet, at: stand.date)
        stand.desk.connected(tablet)
        stand.come("a")
        _ = stand.run(5)
        let lines = stand.desk.takeDecisions().map(\.line)
        #expect(Set(lines).count == 2)
        #expect(lines.allSatisfy { !$0.contains(phone.rawValue) && !$0.contains(tablet.rawValue) })
    }

    @Test func newsOfTheRunBeforeIsNotExplained() {
        var stand = DeskStand()
        stand.desk.open(
            PushDesk.Item(
                key: "old",
                source: .notice(HostNotice(at: stand.date, kind: .done, subject: "old")),
                category: .done,
                waits: false,
                at: stand.date,
                came: nil
            ),
            at: stand.now
        )
        #expect(stand.run(5).isEmpty)
        #expect(stand.desk.takeDecisions().isEmpty)
    }

    @Test func aQuestionAnsweredAtOnceNeverGoes() {
        var stand = DeskStand()
        stand.come("ask:1")
        stand.pass(1)
        stand.go("ask:1")
        #expect(stand.run(3600).isEmpty)
    }

    @Test func whoGaveNoSettingsHearsNothing() {
        var stand = DeskStand(nil)
        stand.come("ask:1")
        stand.come("done", .done, waits: false)
        #expect(stand.run(24 * 3600).isEmpty)
        #expect(stand.desk.next == nil)
    }

    // MARK: - The user at a Mac

    @Test func aQuestionWaitsUntilTheUserLeft() {
        var stand = DeskStand()
        stand.touch()
        stand.come("ask:1")
        #expect(stand.run(119).isEmpty)
        #expect(stand.run(1) == ["ask:1"])
    }

    @Test func aTouchPutsItOff() {
        var stand = DeskStand()
        stand.touch()
        stand.come("ask:1")
        #expect(stand.run(100).isEmpty)
        stand.touch(ago: 10)
        #expect(stand.run(109).isEmpty)
        #expect(stand.run(1) == ["ask:1"])
    }

    @Test func anOlderWordOfAnotherMacChangesNothing() {
        var stand = DeskStand()
        stand.touch()
        stand.touch(ago: 3600)
        stand.come("ask:1")
        #expect(stand.run(119).isEmpty)
    }

    @Test func newsFromBeforeTheLastTouchStaysAtTheMac() {
        var stand = DeskStand()
        stand.come("done", .done, waits: false)
        stand.pass(1)
        stand.touch()
        #expect(stand.run(3600).isEmpty)
    }

    @Test func newsAfterTheLastTouchGoes() {
        var stand = DeskStand()
        stand.touch()
        stand.pass(60)
        stand.come("done", .done, waits: false)
        #expect(stand.run(59).isEmpty)
        #expect(stand.run(1) == ["done"])
    }

    @Test func notOnlyAwayGoesBesideTheUser() {
        var stand = DeskStand(PushSettings(needsMe: true, done: true, automation: true, onlyAway: false))
        stand.touch()
        stand.come("ask:1")
        stand.come("done", .done, waits: false)
        #expect(stand.run(2) == ["ask:1", "done"])
    }

    // MARK: - Settings

    @Test(arguments: [PushDesk.Category.needsMe, .done, .automation])
    func aCategoryTurnedOffIsSilent(category: PushDesk.Category) {
        var stand = DeskStand(
            PushSettings(
                needsMe: category != .needsMe,
                done: category != .done,
                automation: category != .automation,
                onlyAway: true
            )
        )
        for (key, category) in [("a", PushDesk.Category.needsMe), ("b", .done), ("c", .automation)] {
            stand.come(key, category, waits: false)
        }
        let silent = [PushDesk.Category.needsMe: "a", .done: "b", .automation: "c"][category]
        #expect(stand.run(60) == ["a", "b", "c"].filter { $0 != silent })
    }

    @Test func turnedOnItTellsOnlyWhatComesLater() {
        var stand = DeskStand(nil)
        stand.come("ask:old")
        stand.come("done:old", .done, waits: false)
        stand.pass(5)
        _ = stand.desk.set(everything, of: phone, at: stand.date)
        stand.pass(1)
        stand.come("done:new", .done, waits: false)
        #expect(stand.run(3600) == ["done:new"])

        var without = everything
        without.done = false
        _ = stand.desk.set(without, of: phone, at: stand.date)
        stand.come("done:off", .done, waits: false)
        stand.come("ask:1")
        #expect(stand.run(10) == ["ask:1"])
        _ = stand.desk.set(everything, of: phone, at: stand.date)
        #expect(stand.run(3600).isEmpty)
    }

    @Test func theSameSettingsAgainChangeNothing() {
        var stand = DeskStand()
        stand.touch()
        stand.come("ask:1")
        stand.pass(10)
        let isChanged = stand.desk.set(everything, of: phone, at: stand.date)
        #expect(!isChanged)
        #expect(stand.run(110) == ["ask:1"])
    }

    @Test func aRemovedDeviceLeavesNothing() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(2) == ["ask:1"])
        _ = stand.desk.forget(phone)
        #expect(stand.desk.devices.isEmpty)
        stand.come("ask:2")
        #expect(stand.run(3600).isEmpty)
    }

    // MARK: - The host judges

    @Test func whatIsNotNewsNowMayBecomeSo() {
        var stand = DeskStand()
        stand.notNow = ["agent:1"]
        stand.come("agent:1")
        #expect(stand.run(10).isEmpty)
        stand.notNow = []
        stand.desk.settleAgain("agent:1", at: stand.now)
        #expect(stand.due().isEmpty)
        #expect(stand.run(2) == ["agent:1"])
    }

    @Test func whatIsNeverNewsIsForgotten() {
        var stand = DeskStand()
        stand.never = ["agent:1"]
        stand.come("agent:1", waits: false)
        #expect(stand.run(10).isEmpty)
        stand.never = []
        #expect(stand.run(3600).isEmpty)
    }

    // MARK: - Withdrawals

    @Test func whatIsOverIsTakenBackTogether() {
        var stand = DeskStand()
        stand.come("ask:1")
        stand.come("ask:2")
        stand.come("ask:3")
        #expect(stand.run(2).count == 3)
        stand.go("ask:1")
        #expect(stand.run(4).isEmpty)
        stand.go("ask:2")
        #expect(stand.run(1) == ["-ask:1", "-ask:2"])
        #expect(stand.run(3600).isEmpty)
        #expect(stand.desk.devices[phone]?.sent.keys.sorted() == ["ask:3"])
    }

    @Test func newsOfTheSameKeyGoesInsteadOfAWithdrawal() {
        var stand = DeskStand()
        stand.come("agent:1")
        #expect(stand.run(5) == ["agent:1"])
        stand.go("agent:1")
        stand.pass(4)
        stand.come("agent:1", .done, waits: false)
        #expect(stand.run(3600) == ["agent:1"])
    }

    @Test func newsThatDoesNotRingStillTakesTheOldBack() {
        var without = everything
        without.done = false
        var stand = DeskStand(without)
        stand.come("agent:1")
        #expect(stand.run(5) == ["agent:1"])
        stand.go("agent:1")
        stand.come("agent:1", .done, waits: false)
        #expect(stand.run(3600) == ["-agent:1"])
    }

    @Test func whatNeverRangIsNotTakenBack() {
        var stand = DeskStand()
        stand.touch()
        stand.come("ask:1")
        stand.pass(5)
        stand.go("ask:1")
        #expect(stand.run(3600).isEmpty)
    }

    @Test func aLateAnswerOfTheRelayTakesBackWhatIsOver() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(3, answering: nil) == ["ask:1"])
        stand.go("ask:1")
        stand.reply(.sent, to: "ask:1")
        #expect(stand.run(5) == ["-ask:1"])
    }

    @Test func manyWithdrawalsGoInParts() {
        var stand = DeskStand()
        let keys = (100..<170).map { "ask:\($0)" }
        for key in keys { stand.come(key) }
        #expect(stand.run(2).count == 70)
        for key in keys { stand.go(key) }
        stand.pass(5)
        let parts = stand.desk.due(at: stand.now, date: stand.date) { _ in .tell }
        #expect(parts.count == 3)
    }

    // MARK: - The way there

    @Test func aFailedPushIsTriedThreeTimesMore() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(3, answering: .later) == ["ask:1"])
        #expect(stand.run(28, answering: .later).isEmpty)
        #expect(stand.run(1, answering: .later) == ["ask:1"])
        #expect(stand.run(120, answering: .later) == ["ask:1"])
        #expect(stand.run(600, answering: .later) == ["ask:1"])
        #expect(stand.run(24 * 3600, answering: .later).isEmpty)
    }

    @Test(arguments: [PushReply.Result.later, .sent])
    func whatTheDeviceShowedCountsWhateverTheRelaySaid(result: PushReply.Result) {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(3, answering: result) == ["ask:1"])
        stand.reply(.shown, to: "ask:1")
        #expect(stand.run(3600).isEmpty)
        #expect(stand.desk.devices[phone]?.sent.keys.sorted() == ["ask:1"])
    }

    @Test func theDevicesWordMayComeFirst() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(3, answering: nil) == ["ask:1"])
        stand.reply(.shown, to: "ask:1")
        stand.reply(.sent, to: "ask:1")
        #expect(stand.run(3600).isEmpty)
    }

    @Test func silenceOfTheRelayIsAFailure() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(2 + 15 + 29, answering: nil) == ["ask:1"])
        #expect(stand.run(1) == ["ask:1"])
        #expect(stand.run(3600).isEmpty)
    }

    @Test(arguments: [PushReply.Result.noToken, .refused, .unavailable, PushReply.Result(rawValue: "new")])
    func aFinalAnswerIsNotTriedAgain(result: PushReply.Result) {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(24 * 3600, answering: result) == ["ask:1"])
        stand.come("ask:2")
        #expect(stand.run(10) == ["ask:2"])
    }

    @Test func withoutAConnectionItWaitsForOne() {
        var stand = DeskStand()
        stand.desk.disconnected(phone, at: stand.now)
        stand.come("ask:1")
        stand.come("ask:2")
        #expect(stand.run(3600).isEmpty)
        stand.go("ask:2")
        stand.desk.connected(phone)
        #expect(stand.due() == ["ask:1"])
    }

    @Test func aConnectionCutBeforeTheAnswerRepeatsAtOnce() {
        var stand = DeskStand()
        stand.come("ask:1")
        #expect(stand.run(3, answering: nil) == ["ask:1"])
        stand.desk.disconnected(phone, at: stand.now)
        #expect(stand.due().isEmpty)
        stand.desk.connected(phone)
        #expect(stand.due() == ["ask:1"])
        #expect(stand.run(3600).isEmpty)
    }

    @Test func oldNewsIsNotToldToAConnectionThatCame() {
        var stand = DeskStand()
        stand.desk.disconnected(phone, at: stand.now)
        stand.come("done", .done, waits: false)
        stand.come("ask:1")
        stand.pass(12 * 3600)
        stand.desk.connected(phone)
        #expect(stand.due() == ["ask:1"])
    }

    @Test func aStrangersAnswerIsNotTaken() {
        var stand = DeskStand()
        stand.come("ask:1")
        stand.pass(2)
        let push = stand.desk.due(at: stand.now, date: stand.date) { _ in .tell }[0]
        let other = HostEngine.DeviceID(rawValue: "other")
        let reply = PushReply(channel: push.number, result: .sent)
        guard case .nothing = stand.desk.replied(reply, to: other, at: stand.now) else {
            Issue.record("taken")
            return
        }
        #expect(stand.desk.devices[phone]?.sent.isEmpty == true)
    }

    // MARK: - A restart

    @Test func afterARestartItLooksOnlyOnceAMacCouldSpeak() {
        var before = DeskStand()
        before.come("agent:1")
        #expect(before.run(5) == ["agent:1"])

        var stand = DeskStand(nil, devices: before.desk.devices)
        stand.now -= .seconds(30)
        stand.date = before.date
        for (key, waits) in [("agent:1", true), ("agent:2", true), ("agent:3", false)] {
            let notice = HostNotice(at: before.date, kind: .needsYou, subject: key)
            stand.desk.open(
                PushDesk.Item(
                    key: key,
                    source: .notice(notice),
                    category: .needsMe,
                    waits: waits,
                    at: key == "agent:1" ? Timestamp(rawValue: before.date.rawValue - 5000) : before.date,
                    came: nil
                ),
                at: stand.now
            )
        }
        #expect(stand.run(29).isEmpty)
        #expect(stand.run(3600) == ["agent:2"])
    }

    @Test func theMacsWordInThatTimeIsHeard() {
        var before = DeskStand()
        before.come("agent:1")
        var stand = DeskStand(nil, devices: before.desk.devices)
        stand.now -= .seconds(30)
        stand.come("agent:1")
        #expect(stand.run(20).isEmpty)
        stand.touch()
        #expect(stand.run(100).isEmpty)
    }

    @Test func questionsOfTheRunBeforeAreTakenBack() {
        var before = DeskStand()
        before.come("ask:1")
        let setup = SetupOfWorkspace(project: ProjectID(), id: UUID(), setup: WorkspaceSetup(.waitsForApproval))
        before.setupWaits(setup)
        #expect(before.run(5).count == 2)

        var stand = DeskStand(nil, devices: before.desk.devices)
        stand.now -= .seconds(30)
        stand.date = Timestamp(rawValue: before.date.rawValue + 1000)
        stand.setupWaits(setup)
        #expect(stand.run(3600) == ["-ask:1"])
    }

    @Test func aNewQuestionRightAfterARestartIsNoOldOne() {
        var before = DeskStand()
        before.come("agent:1")
        #expect(before.run(5) == ["agent:1"])

        var stand = DeskStand(nil, devices: before.desk.devices)
        stand.now -= .seconds(30)
        stand.date = Timestamp(rawValue: before.date.rawValue + 1000)
        stand.come("agent:1")
        #expect(stand.run(3600) == ["agent:1"])
    }
}
