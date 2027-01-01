#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Drakkar's own update window and notices, with no Sparkle window.
///
/// A background download ready while two claudes work tells its notice, What's new shows the notes over it, Restart now
/// asks over the busy agents first; Check for Updates… opens the window on the update in hand. Then the manual path in the same window: checking, a check that
/// failed and Retry, up to date, the update found with its notes and the automatic updates box, the download, hidden
/// to the corner of the status bar and opened again from its list, a download that failed and Retry, ready with the busy agents listed,
/// an installation that stopped (no permission, a damaged download) and Retry. With automatic updates off a find is told with
/// Install…, and a background download that failed with Retry. A held installation that ended without installing leaves
/// Ready quietly, and Check for Updates… asks again. A newer version that replaces a downloaded one is told in its place.
///
/// The updater is ``PlayedUpdater``: the scenario plays what Sparkle tells, as drakkar.run's answer has no window.
enum UpdatesScenario {
    private static let offer = UpdateSample.offer()
    private static let firstChange = UpdateSample.notes.lines[0]

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarState/App/AppUpdates.swift",
            "Sources/DrakkarState/App/UpdateWindowApp.swift",
            "Sources/DrakkarCore/Updates/",
            "Sources/DrakkarUI/Updates/",
            "Sources/DrakkarUI/Notices/NoticePresenter+Updates.swift",
            "Sources/DrakkarUI/Components/NoticeView.swift",
            "Sources/DrakkarUI/Components/ActivityBar.swift",
            "Sources/DrakkarUI/Components/ActivityPopover.swift",
            "Sources/DrakkarState/App/ActivityCenter.swift",
            "Sources/DrakkarUI/Dialogs/BusyAgentsDialog.swift",
            "Sources/Drakkar/MainMenu.swift",
            "Sources/Drakkar/Debug/Scenarios/PlayedUpdater.swift",
            "Sources/DrakkarState/App/UpdateHold.swift",
            "Sources/DrakkarState/App/UpdateReplacement.swift",
            "Sources/DrakkarState/App/UpdateWatch.swift",
        ),
        summary: "Updates: a background download's notice with What's new and Restart now over busy agents; the "
            + "update window checking, failing, up to date, the update found, downloading, hidden to the status "
            + "bar's corner and back from its list, failing and ready, an installation that stopped; "
            + "Install… with automatic updates off; a failed background download's Retry; a newer version in place of "
            + "a downloaded one",
        playsUpdates: true
    ) { s in
        let updater = try s.found(s.app.playedUpdater, "the played updater")
        let tabs = try await QuitBusyScenario.twoClaudeTabs(in: "shop", s: s)
        let (window, project) = (tabs.window, tabs.project)
        try await s.prepare("The user gives both claudes a task") {
            for pane in tabs.claudes {
                s.app.store.handle(
                    ClaudeHookEvent(
                        name: .userPromptSubmit,
                        sessionID: pane.sessionID ?? "session",
                        agentID: pane.agentID
                    )
                )
            }
        }
        try await background(updater, window: window, project: project, s: s)
        try await manual(updater, window: window, s: s)
        try await automaticOff(updater, window: window, s: s)
        try await heldInstallationEnded(updater, window: window, s: s)
        try await replacedByNewer(updater, window: window, s: s)
    }

    // MARK: - The background path

    private static func background(
        _ updater: PlayedUpdater,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let stack = try s.found(NoticeStack.of(window), "the window's notices")
        try await s.prepare("Sparkle downloads 0.1.3 in the background; the pointer rests on the notices") {
            s.app.store.noticeCenter.hold(stack.place)
            updater.play(.downloadingInBackground(offer))
        }
        try await s.step("Sparkle has downloaded and checked it") {
            updater.play(.ready(offer))
        } expect: {
            let notice = try s.notice("Drakkar 0.1.3 is ready", saying: firstChange, in: window)
            for text in ["+1 more", "or it installs when you quit"] {
                _ = try s.ui.label(text, in: window, inside: notice)
            }
            for link in ["Restart now", "What’s new"] { _ = try s.ui.button(link, in: window, inside: notice) }
        }
        await s.shot("notice-ready", of: window)

        try await s.step("Click What’s new") {
            let notice = try s.notice("Drakkar 0.1.3 is ready", in: window)
            try s.user.press(try s.ui.button("What’s new", in: window, inside: notice))
        } expect: {
            _ = try s.ui.label("What’s new in 0.1.3", in: window)
            _ = try s.ui.label("FIXED", in: window)
            _ = try s.ui.label(UpdateSample.notes.lines[1], in: window)
            _ = try s.ui.button("All releases on drakkar.run", in: window)
            _ = try s.notice("Drakkar 0.1.3 is ready", in: window)
        }
        await s.shot("whats-new", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.labels("What’s new in 0.1.3", in: window).isEmpty, "What’s new closed", got: "open")
        }

        try await s.step("Click Restart now while both claudes work") {
            let notice = try s.notice("Drakkar 0.1.3 is ready", in: window)
            try s.user.press(try s.ui.button("Restart now", in: window, inside: notice))
        } expect: {
            let dialog = try s.ui.requireDialog(UpdateRestart.title, in: window)
            _ = try s.ui.label(
                "2 agents are still working or waiting for you. Restarting stops them; their sessions can be resumed "
                    + "after the update.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label(project.mainName, in: window, inside: dialog)
            _ = try s.ui.button("Restart", in: window, inside: dialog)
            try s.check(updater.restarts == 0, "no restart before the answer", got: "\(updater.restarts)")
        }
        await s.shot("restart-question", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog(UpdateRestart.title, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(UpdateRestart.title, in: window) == nil, "the question closed", got: "open")
            try s.check(updater.restarts == 0, "no restart", got: "\(updater.restarts)")
        }
        try await s.prepare("The pointer leaves the notices") { s.app.store.noticeCenter.release(stack.place) }

        try await s.step("Choose Drakkar › Check for Updates…") {
            try s.user.choose("Drakkar", "Check for Updates…", in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is ready", in: window)
            _ = try s.ui.label("you have \(PlayedUpdater.installed)", in: window, inside: dialog)
            _ = try s.ui.label("your branch", in: window, inside: dialog)
            _ = try s.ui.button("Restart to update", in: window, inside: dialog)
            try s.check(updater.checks == 0, "no check: the update is in hand", got: "\(updater.checks) checks")
        }
        await s.shot("window-ready-busy", of: window)

        try await s.step("Click Later") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is ready", in: window)
            try s.user.press(try s.ui.button("Later", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Drakkar 0.1.3 is ready", in: window) == nil, "the window closed", got: "open")
            try s.check(updater.restarts == 0, "no restart", got: "\(updater.restarts)")
        }
    }

    // MARK: - The update window

    private static func manual(_ updater: PlayedUpdater, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("Drakkar restarted into 0.1.3 and found nothing newer since") { updater.play(.upToDate) }

        try await s.step("Choose Drakkar › Check for Updates…") {
            try s.user.choose("Drakkar", "Check for Updates…", in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Checking for updates…", in: window)
            _ = try s.ui.label("Asking drakkar.run for a newer version", in: window, inside: dialog)
            try s.check(updater.checks == 1, "a check", got: "\(updater.checks)")
        }
        await s.shot("window-checking", of: window)

        try await s.step("drakkar.run does not answer") {
            updater.play(.failed(UpdateFailure(.check, reason: "drakkar.run did not answer: this Mac is offline.")))
        } expect: {
            let dialog = try s.ui.requireDialog("Could not check for updates", in: window)
            _ = try s.ui.label("drakkar.run did not answer: this Mac is offline.", in: window, inside: dialog)
            _ = try s.ui.button("Retry", in: window, inside: dialog)
        }
        await s.shot("window-check-failed", of: window)

        try await s.step("Click Retry") {
            try s.user.press(
                try s.ui.button(
                    "Retry",
                    in: window,
                    inside: try s.ui.requireDialog("Could not check for updates", in: window)
                )
            )
        } expect: {
            _ = try s.ui.requireDialog("Checking for updates…", in: window)
            try s.check(updater.checks == 2, "a second check", got: "\(updater.checks)")
        }

        try await s.step("drakkar.run has nothing newer") {
            updater.play(.upToDate)
        } expect: {
            let dialog = try s.ui.requireDialog("You’re up to date", in: window)
            _ = try s.ui.label("Drakkar \(PlayedUpdater.installed) is the newest version.", in: window, inside: dialog)
        }
        await s.shot("window-up-to-date", of: window)

        try await s.step("Click OK") {
            try s.user.press(
                try s.ui.button("OK", in: window, inside: try s.ui.requireDialog("You’re up to date", in: window))
            )
        } expect: {
            try s.check(s.ui.dialog("You’re up to date", in: window) == nil, "the window closed", got: "open")
        }

        try await s.step("Choose Drakkar › Check for Updates…; drakkar.run offers 0.1.3") {
            try s.user.choose("Drakkar", "Check for Updates…", in: window)
            updater.play(.found(offer, downloaded: false, userAsked: true))
        } expect: {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            _ = try s.ui.label("FIXED", in: window, inside: dialog)
            _ = try s.ui.label(firstChange, in: window, inside: dialog)
            _ = try s.ui.label("141.4 MB · December 6, 2026 · ", in: window, inside: dialog)
            let box = try s.ui.checkbox("Download and install updates automatically", in: window, inside: dialog)
            try s.check(box.isOn, "the box on, as the switch is", got: "off")
            for button in ["Skip this version", "Later", "Install update"] {
                _ = try s.ui.button(button, in: window, inside: dialog)
            }
        }
        await s.shot("window-available", of: window)

        try await s.step("drakkar.run offers 0.1.3 with a long list of changes") {
            updater.play(
                .found(UpdateSample.offer(notes: UpdateSample.longNotes), downloaded: false, userAsked: true)
            )
        } expect: {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            let box = try s.ui.checkbox("Download and install updates automatically", in: window, inside: dialog)
            try s.check(
                box.visibleRect.contains(box.bounds),
                "the box in sight under the list",
                got: "\(box.visibleRect)"
            )
            let last = try s.found(UpdateSample.longNotes.lines.last, "the last change")
            let line = try s.found(s.ui.labels(last, in: window).first, "the last change in the list")
            try s.check(
                !line.visibleRect.intersects(line.bounds),
                "the list's end out of sight",
                got: "\(line.visibleRect)"
            )
            let list = try s.found(line.enclosingScrollView, "the list's scroll view")
            list.documentView?.scrollToVisible(line.convert(line.bounds, to: list.documentView))
            try s.check(
                line.visibleRect.contains(line.bounds),
                "the last change after scrolling the list",
                got: "\(line.visibleRect)"
            )
            list.documentView?.scroll(.zero)
        }
        await s.shot("window-available-long", of: window)
        try await s.step("drakkar.run offers the short list again") {
            updater.play(.found(offer, downloaded: false, userAsked: true))
        } expect: {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            _ = try s.ui.label(firstChange, in: window, inside: dialog)
        }

        try await s.step("Click the automatic updates box") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            try s.user.press(
                try s.ui.checkbox("Download and install updates automatically", in: window, inside: dialog)
            )
        } expect: {
            try s.check(!s.app.store.settings.checkForUpdates, "Settings › General's switch off", got: "on")
            try s.check(updater.automatic.last == false, "the updater told", got: "\(updater.automatic)")
        }

        try await s.step("Click the box again") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            try s.user.press(
                try s.ui.checkbox("Download and install updates automatically", in: window, inside: dialog)
            )
        } expect: {
            try s.check(s.app.store.settings.checkForUpdates, "Settings › General's switch on", got: "off")
        }

        try await s.step("Click Install update; half of it arrives") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            try s.user.press(try s.ui.button("Install update", in: window, inside: dialog))
            updater.play(.downloadStarted(expected: offer.size), .downloaded(bytes: 76_200_000))
        } expect: {
            let dialog = try s.ui.requireDialog("Downloading Drakkar 0.1.3", in: window)
            _ = try s.ui.label("76.2 MB of 141.4 MB", in: window, inside: dialog)
            _ = try s.ui.button("Cancel download", in: window, inside: dialog)
            try s.check(updater.choices.last == .install, "Install told to the updater", got: "\(updater.choices)")
        }
        await s.shot("window-downloading", of: window)

        let downloading = "Downloading Drakkar 0.1.3"
        try await s.step("Click Hide: the download goes on in the corner of the status bar") {
            let dialog = try s.ui.requireDialog(downloading, in: window)
            try s.user.press(try s.ui.button("Hide", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(downloading, in: window) == nil, "the window hidden", got: "open")
            let corner = try s.ui.activityCorner(in: window)
            try ScenarioCheckFailure.requireEqual(corner.toolTip, "\(downloading) · 54%", "the corner's tooltip")
            try s.check(s.ui.labels("1 tasks", in: window).isEmpty, "a bar alone for one task", got: "a count")
            try s.check(
                s.app.store.activities.running.isEmpty,
                "the download not among what quitting asks about",
                got: "\(s.app.store.activities.running.map(\.title))"
            )
        }
        await s.shot("download-corner", of: window)

        try await s.step("Click the corner") {
            try s.user.press(try s.ui.activityCorner(in: window))
        } expect: {
            let list = try s.found(s.ui.activityList(in: window), "the list of background tasks")
            for text in ["THIS MAC", downloading, "54%", "76.2 MB of 141.4 MB"] {
                _ = try s.ui.label(text, in: window, inside: list)
            }
            _ = try s.ui.button("Cancel", in: window, inside: list)
        }
        await s.shot("download-list", of: window)

        try await s.step("Click the download's row: the update window opens on it") {
            try s.user.press(try s.ui.activityRow("\(downloading) · 54%", in: window))
        } expect: {
            try s.check(s.ui.activityList(in: window) == nil, "the list closed", got: "open")
            let dialog = try s.ui.requireDialog(downloading, in: window)
            _ = try s.ui.label("76.2 MB of 141.4 MB", in: window, inside: dialog)
            try s.check(s.ui.hasNoActivityCorner(in: window), "no corner while the window shows it", got: "the corner")
        }

        try await s.step("The connection drops") {
            updater.play(.failed(UpdateFailure(.download, reason: "the connection was lost.")))
        } expect: {
            let dialog = try s.ui.requireDialog("Could not download Drakkar 0.1.3", in: window)
            _ = try s.ui.label(
                "The download stopped at 76.2 MB of 141.4 MB: the connection was lost.",
                in: window,
                inside: dialog
            )
        }
        await s.shot("window-download-failed", of: window)

        try await s.step("Click Retry; it downloads whole") {
            let dialog = try s.ui.requireDialog("Could not download Drakkar 0.1.3", in: window)
            try s.user.press(try s.ui.button("Retry", in: window, inside: dialog))
            updater.play(
                .found(offer, downloaded: false, userAsked: true),
                .downloadStarted(expected: offer.size),
                .downloaded(bytes: offer.size ?? 0),
                .ready(offer)
            )
        } expect: {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is ready", in: window)
            _ = try s.ui.label(
                "Downloaded and checked. Drakkar restarts and reopens your projects and tabs.",
                in: window,
                inside: dialog
            )
            try s.check(
                updater.choices.suffix(2) == [.install, .install],
                "Retry installs at once",
                got: "\(updater.choices)"
            )
        }

        try await installFailed(updater, window: window, s: s)

        try await s.step("Click Later") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is ready", in: window)
            try s.user.press(try s.ui.button("Later", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Drakkar 0.1.3 is ready", in: window) == nil, "the window closed", got: "open")
            try s.check(updater.choices.last == .later, "Later told to the updater", got: "\(updater.choices)")
        }
    }

    // MARK: - An installation that stopped

    private static func installFailed(_ updater: PlayedUpdater, window: NSWindow, s: ScenarioContext) async throws {
        let ready = "Drakkar 0.1.3 is ready"
        let failed = "Could not install Drakkar 0.1.3"
        let keepsWorking = "Drakkar \(PlayedUpdater.installed) keeps working meanwhile."
        let denied = InstallProblem.noPermission(folder: "/Applications")
        try await s.step("Click Restart to update; macOS does not let Drakkar replace itself") {
            let dialog = try s.ui.requireDialog(ready, in: window)
            try s.user.press(try s.ui.button("Restart to update", in: window, inside: dialog))
            updater.play(.installFailed(denied))
        } expect: {
            let dialog = try s.ui.requireDialog(failed, in: window)
            _ = try s.ui.label("you have \(PlayedUpdater.installed)", in: window, inside: dialog)
            _ = try s.ui.label(denied.sentence, in: window, inside: dialog)
            _ = try s.ui.label("\(denied.retry) \(keepsWorking)", in: window, inside: dialog)
            for button in ["Close", "Retry"] { _ = try s.ui.button(button, in: window, inside: dialog) }
            try s.check(updater.restarts == 1, "the restart asked of the updater", got: "\(updater.restarts)")
        }
        await s.shot("window-install-failed", of: window)

        let checks = updater.checks
        try await s.step("Click Retry; it downloads again") {
            let dialog = try s.ui.requireDialog(failed, in: window)
            try s.user.press(try s.ui.button("Retry", in: window, inside: dialog))
            updater.play(
                .found(offer, downloaded: false, userAsked: true),
                .downloadStarted(expected: offer.size),
                .downloaded(bytes: offer.size ?? 0),
                .ready(offer)
            )
        } expect: {
            _ = try s.ui.requireDialog(ready, in: window)
            try s.check(updater.checks == checks + 1, "a check that downloads again", got: "\(updater.checks)")
        }

        try await s.step("Click Restart to update; the downloaded update is damaged") {
            let dialog = try s.ui.requireDialog(ready, in: window)
            try s.user.press(try s.ui.button("Restart to update", in: window, inside: dialog))
            updater.play(.installFailed(.damaged))
        } expect: {
            let dialog = try s.ui.requireDialog(failed, in: window)
            _ = try s.ui.label(InstallProblem.damaged.sentence, in: window, inside: dialog)
            _ = try s.ui.label("\(InstallProblem.damaged.retry) \(keepsWorking)", in: window, inside: dialog)
        }
        await s.shot("window-install-damaged", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(failed, in: window) == nil, "the window closed", got: "open")
        }

        try await s.step("Choose Drakkar › Check for Updates…: the window opens on why it stopped") {
            try s.user.choose("Drakkar", "Check for Updates…", in: window)
        } expect: {
            _ = try s.ui.requireDialog(failed, in: window)
            try s.check(updater.checks == checks + 1, "no check", got: "\(updater.checks - checks - 1) more")
        }

        try await s.step("Click Retry; it downloads again") {
            let dialog = try s.ui.requireDialog(failed, in: window)
            try s.user.press(try s.ui.button("Retry", in: window, inside: dialog))
            updater.play(
                .found(offer, downloaded: false, userAsked: true),
                .downloadStarted(expected: offer.size),
                .downloaded(bytes: offer.size ?? 0),
                .ready(offer)
            )
        } expect: {
            _ = try s.ui.requireDialog(ready, in: window)
        }
    }

    // MARK: - Automatic updates off, and a failed background download

    private static func automaticOff(_ updater: PlayedUpdater, window: NSWindow, s: ScenarioContext) async throws {
        let later = UpdateSample.offer("0.1.4")
        let stack = try s.found(NoticeStack.of(window), "the window's notices")
        try await s.prepare("Automatic updates are off; the pointer rests on the notices") {
            var settings = s.app.store.settings
            settings.checkForUpdates = false
            await s.app.store.appSettings.save(settings)
            s.app.store.noticeCenter.hold(stack.place)
        }
        try await s.step("The daily check finds 0.1.4") {
            updater.play(.found(later, downloaded: false, userAsked: false))
        } expect: {
            let notice = try s.notice("Drakkar 0.1.4 is available", saying: firstChange, in: window)
            for link in ["Install…", "What’s new"] { _ = try s.ui.button(link, in: window, inside: notice) }
        }
        await s.shot("notice-available", of: window)

        try await s.step("Click Install…") {
            let notice = try s.notice("Drakkar 0.1.4 is available", in: window)
            try s.user.press(try s.ui.button("Install…", in: window, inside: notice))
        } expect: {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.4 is available", in: window)
            let box = try s.ui.checkbox("Download and install updates automatically", in: window, inside: dialog)
            try s.check(!box.isOn, "the box off, as the switch is", got: "on")
        }

        try await s.step("Click Skip this version") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.4 is available", in: window)
            try s.user.press(try s.ui.button("Skip this version", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Drakkar 0.1.4 is available", in: window) == nil, "the window closed", got: "open")
            try s.check(updater.choices.last == .skip, "Skip told to the updater", got: "\(updater.choices)")
        }

        try await s.step("A background download of 0.1.4 stops") {
            updater.play(
                .downloadingInBackground(later),
                .failed(UpdateFailure(.download, reason: "the connection was lost."))
            )
        } expect: {
            let notice = try s.notice(
                "Could not download Drakkar 0.1.4",
                saying: "The download stopped: the connection was lost.",
                in: window
            )
            _ = try s.ui.button("Retry", in: window, inside: notice)
        }
        await s.shot("notice-download-failed", of: window)

        let checks = updater.checks
        try await s.step("Click Retry") {
            let notice = try s.notice("Could not download Drakkar 0.1.4", in: window)
            try s.user.press(try s.ui.button("Retry", in: window, inside: notice))
        } expect: {
            try s.check(updater.checks == checks + 1, "a check that downloads again", got: "\(updater.checks)")
            try s.check(s.ui.dialog("Checking for updates…", in: window) == nil, "no window", got: "one")
        }
        try await s.prepare("The pointer leaves the notices") { s.app.store.noticeCenter.release(stack.place) }
    }

    // MARK: - A held installation that ended

    private static func heldInstallationEnded(
        _ updater: PlayedUpdater,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Sparkle has 0.1.3 downloaded in the background and holds its installation") {
            updater.play(.ready(offer))
        } expect: {
            _ = try s.notice("Drakkar 0.1.3 is ready", in: window)
        }

        try await s.step("The held installation ends without installing") {
            updater.play(.readyWithdrawn(offer))
        } expect: {
            try s.check((try? s.notice("Drakkar 0.1.3 is ready", in: window)) == nil, "the notice gone", got: "shown")
        }

        let checks = updater.checks
        try await s.step("Choose Drakkar › Check for Updates…: Sparkle is asked again") {
            try s.user.choose("Drakkar", "Check for Updates…", in: window)
        } expect: {
            _ = try s.ui.requireDialog("Checking for updates…", in: window)
            try s.check(updater.checks == checks + 1, "a check", got: "\(updater.checks - checks) checks")
        }

        try await s.step("drakkar.run offers 0.1.3 again") {
            updater.play(.found(offer, downloaded: false, userAsked: true))
        } expect: {
            _ = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
        }

        try await s.step("Click Later") {
            let dialog = try s.ui.requireDialog("Drakkar 0.1.3 is available", in: window)
            try s.user.press(try s.ui.button("Later", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Drakkar 0.1.3 is available", in: window) == nil, "the window closed", got: "open")
        }
    }

    // MARK: - A newer version in place of a downloaded one

    private static func replacedByNewer(
        _ updater: PlayedUpdater,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let newer = UpdateSample.offer("0.1.4")
        try await s.step("Sparkle has 0.1.3 downloaded in the background") {
            updater.play(.ready(offer))
        } expect: {
            _ = try s.notice("Drakkar 0.1.3 is ready", in: window)
        }

        try await s.step("0.1.4 is out and downloads in its place") {
            updater.play(.readyWithdrawn(offer), .downloadingInBackground(newer))
        } expect: {
            try s.check((try? s.notice("Drakkar 0.1.3 is ready", in: window)) == nil, "the notice gone", got: "shown")
            let corner = try s.ui.activityCorner(in: window)
            try s.check(
                corner.toolTip?.hasPrefix("Downloading Drakkar 0.1.4") == true,
                "the download in the status bar",
                got: corner.toolTip ?? "none"
            )
        }

        let restarts = updater.restarts
        try await s.step("0.1.4 is downloaded") {
            updater.play(.ready(newer))
        } expect: {
            let notice = try s.notice("Drakkar 0.1.4 is ready", in: window)
            _ = try s.ui.button("Restart now", in: window, inside: notice)
            try s.check(updater.restarts == restarts, "no restart by itself", got: "\(updater.restarts - restarts)")
        }
    }
}
#endif
