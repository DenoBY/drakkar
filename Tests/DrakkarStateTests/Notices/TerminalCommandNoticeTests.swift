import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The end of a long command in a shell tab out of sight, and the terminal bell with the terminal category's sound.
@MainActor
@Suite("Terminal commands and the bell")
struct TerminalCommandNoticeTests {
    private let hand = HandClock()
    private let harness = Harness()
    private let effects = NoticeEffects()

    /// A project with two shell tabs, `hidden` behind `shown`, in the key window; the terminal category plays Glass.
    private struct Shells {
        let project: ProjectStore
        let window: NoticeWindow
        let hidden: PaneModel
        let shown: PaneModel
    }

    private func shells() async throws -> Shells {
        let project = await harness.open()
        let hidden = project.tabState.newTab(.shell)
        let shown = project.tabState.newTab(.shell)
        project.tabState.activate(shown)
        let window = try #require(harness.store.appWindows.window(of: project))
        harness.store.appWindows.keyWindowID = window.id
        harness.store.appSettings.settings.notifications[.terminal].sound = .system("Glass")
        harness.store.noticeCenter.clock = hand.clock
        effects.follow(harness.store)
        return Shells(
            project: project,
            window: .project(window.id),
            hidden: try #require(hidden.orderedPanes.first),
            shown: try #require(shown.orderedPanes.first)
        )
    }

    private var center: NoticeCenter {
        harness.store.noticeCenter
    }

    @Test("A command of 30 s or more in a tab out of sight tells its end, with its time")
    func longCommandOutOfSight() async throws {
        let shells = try await shells()
        shells.hidden.terminalTitle = "npm run build"
        shells.project.panePrograms.commandFinished(in: shells.hidden, exitCode: 0, duration: .seconds(134))
        let notice = try #require(center.stack(in: shells.window).first)
        guard case .command(let command) = notice.content else {
            Issue.record("Not a command's notice: \(notice.content)")
            return
        }
        #expect(command.title == "npm run build finished in 2m 14s")
        #expect(command.alert == nil)
        #expect(notice.category == .terminal)
        #expect(notice.source.tab == shells.project.tab(of: shells.hidden)?.id)
        #expect(effects.sounds == [.system("Glass")])
    }

    @Test("A failed long command says so, and its exit code in red")
    func failedCommand() async throws {
        let shells = try await shells()
        shells.hidden.terminalTitle = "npm test"
        shells.project.panePrograms.commandFinished(in: shells.hidden, exitCode: 1, duration: .seconds(48))
        guard case .command(let command)? = center.stack(in: shells.window).first?.content else {
            Issue.record("No command's notice")
            return
        }
        #expect(command.title == "npm test failed in 48s")
        #expect(command.alert == "Exit code 1")
    }

    @Test("A short command, one in the tab in front and one in an agent's tab tell nothing")
    func quietCommands() async throws {
        let shells = try await shells()
        shells.project.panePrograms.commandFinished(in: shells.hidden, exitCode: 0, duration: .seconds(29))
        shells.project.panePrograms.commandFinished(in: shells.shown, exitCode: 0, duration: .seconds(90))
        let agentTab = shells.project.tabState.newTab(.claude)
        shells.project.tabState.activate(try #require(shells.project.tab(of: shells.shown)))
        let shell = try #require(shells.project.tabState.split(.sideBySide, kind: .shell, in: agentTab))
        shells.project.panePrograms.commandFinished(in: shell, exitCode: 0, duration: .seconds(90))
        #expect(center.stacks.values.joined().isEmpty)
        #expect(center.history.isEmpty)
    }

    @Test("Durations read in seconds, minutes and seconds, hours and minutes")
    func spans() {
        #expect(FinishedCommand.span(.seconds(48)) == "48s")
        #expect(FinishedCommand.span(.seconds(134)) == "2m 14s")
        #expect(FinishedCommand.span(.seconds(120)) == "2m")
        #expect(FinishedCommand.span(.seconds(3780)) == "1h 3m")
        #expect(FinishedCommand.span(.seconds(7200)) == "2h")
    }

    @Test("The bell plays the terminal category's sound once in a burst, and again after a pause")
    func bellFollowsTheSound() async throws {
        let shells = try await shells()
        for _ in 0..<5 { harness.store.appNotices.terminalRang(in: shells.hidden) }
        #expect(effects.sounds == [.system("Glass")])
        hand.advance(by: NoticeCenter.bellPause)
        harness.store.appNotices.terminalRang(in: shells.shown)
        #expect(effects.sounds == [.system("Glass"), .system("Glass")])
        hand.advance(by: NoticeCenter.bellPause)
        harness.store.noticeCenter.toggleMute()
        harness.store.appNotices.terminalRang(in: shells.shown)
        #expect(effects.sounds.count == 2)
    }

    @Test("The bell is silent with None, with the category shown nowhere, and in an agent's pane")
    func silentBell() async throws {
        let shells = try await shells()
        let agent = try #require(shells.project.tabState.newTab(.claude).agentPane)
        harness.store.appNotices.terminalRang(in: agent)
        harness.store.appSettings.settings.notifications.setShown(false, for: .terminal)
        harness.store.appNotices.terminalRang(in: shells.hidden)
        harness.store.appSettings.settings.notifications.setShown(true, for: .terminal)
        harness.store.appSettings.settings.notifications[.terminal].sound = .none
        hand.advance(by: NoticeCenter.bellPause)
        harness.store.appNotices.terminalRang(in: shells.hidden)
        #expect(effects.sounds.isEmpty)
    }
}
