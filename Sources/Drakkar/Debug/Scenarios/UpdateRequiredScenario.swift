#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A Drakkar older than its data: the launch stops before it reads anything and asks for the update in a window of
/// its own.
///
/// The first launch records its version, 0.1.2, and a newer Drakkar's launch is recorded after it. The second launch
/// shows Update Drakkar to continue and nothing else; Esc does nothing; Update finds nothing newer, Check again fails,
/// Return retries, finds 0.1.3, downloads it and gets it ready, and Restart to update restarts into it.
enum UpdateRequiredScenario {
    private static let offer = UpdateSample.offer()

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarServices/Persistence/LastDrakkar.swift",
            "Sources/DrakkarState/App/UpdateRequired.swift",
            "Sources/DrakkarUI/Updates/UpdateRequiredWindow.swift",
            "Sources/DrakkarUI/Updates/UpdateParts.swift",
        ),
        summary: "Data of a newer Drakkar: the launch stops at Update Drakkar to continue; no newer version, a check "
            + "that failed, the download and Restart to update",
        launches: 2,
        playsUpdates: true
    ) { s in
        let folder = LaunchEnvironment.scenarioFolder(root: s.root.url)
        if s.launch == 1 {
            try await newerDrakkarLaunches(folder: folder, s: s)
        } else {
            try await updateRequired(folder: folder, s: s)
        }
    }

    // MARK: - The first launch

    private static func newerDrakkarLaunches(folder: AppSupportFolder, s: ScenarioContext) async throws {
        let last = LastDrakkar(folder: folder)
        var welcome: NSWindow?
        try await s.step("Look at Welcome: this launch recorded its version") {
        } expect: {
            welcome = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
            try s.check(
                last.isNewer(than: "0.1.1"),
                "0.1.2 recorded as the last launched",
                got: "none newer than 0.1.1"
            )
            try s.check(!last.isNewer(than: PlayedUpdater.installed), "nothing newer than 0.1.2", got: "a newer one")
        }
        try await s.prepare("Drakkar 0.1.3 launches on the same data, and quits") {
            last.record(offer.version)
        }
        try await s.quitForNextLaunch(from: try s.found(welcome, "the Welcome window"))
    }

    // MARK: - The second launch

    private static func updateRequired(folder: AppSupportFolder, s: ScenarioContext) async throws {
        let updater = try s.found(s.app.playedUpdater, "the played updater")
        let window = try s.found(s.app.updateRequired, "the window that asks for the update")
        let ask = "Update Drakkar to continue"
        try await s.step("Look at the window") {
        } expect: {
            let dialog = try s.ui.requireDialog(ask, in: window)
            _ = try s.ui.label("you have \(PlayedUpdater.installed)", in: window, inside: dialog)
            _ = try s.ui.label(
                "Drakkar’s data on this Mac was written by a newer version. This version stops here so it doesn’t "
                    + "damage it.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label(PathKey.tilde(folder.url, home: .homeDirectory), in: window, inside: dialog)
            for button in ["Quit", "Update"] { _ = try s.ui.button(button, in: window, inside: dialog) }
            try s.check(updater.checks == 0, "no check before Update", got: "\(updater.checks)")
        }
        await s.shot("update-required", of: window)

        try await s.step("Press Esc: the window stays") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            _ = try s.ui.requireDialog(ask, in: window)
            try s.check(window.isVisible, "the window on screen", got: "hidden")
        }

        let none = "No newer version yet"
        try await s.step("Click Update; drakkar.run has nothing newer") {
            try s.user.press(try s.ui.button("Update", in: window, inside: try s.ui.requireDialog(ask, in: window)))
            updater.play(.upToDate)
        } expect: {
            let dialog = try s.ui.requireDialog(none, in: window)
            _ = try s.ui.label(
                "drakkar.run has nothing newer than \(PlayedUpdater.installed) yet. The data needs the version that "
                    + "wrote it: check again once it is out.",
                in: window,
                inside: dialog
            )
            for button in ["Quit", "Check again"] { _ = try s.ui.button(button, in: window, inside: dialog) }
            try s.check(updater.checks == 1, "a check", got: "\(updater.checks)")
            try s.check(
                updater.automatic == [false],
                "no daily check nor background download",
                got: "\(updater.automatic)"
            )
        }
        await s.shot("no-newer-version", of: window)

        let failed = "Could not check for updates"
        let offline = "drakkar.run did not answer: this Mac is offline."
        try await s.step("Click Check again; drakkar.run does not answer") {
            let dialog = try s.ui.requireDialog(none, in: window)
            try s.user.press(try s.ui.button("Check again", in: window, inside: dialog))
            updater.play(.failed(UpdateFailure(.check, reason: offline)))
        } expect: {
            let dialog = try s.ui.requireDialog(failed, in: window)
            _ = try s.ui.label(offline, in: window, inside: dialog)
            _ = try s.ui.label("Check the connection, then retry.", in: window, inside: dialog)
            for button in ["Quit", "Retry"] { _ = try s.ui.button(button, in: window, inside: dialog) }
            try s.check(updater.checks == 2, "a second check", got: "\(updater.checks)")
        }
        await s.shot("check-failed", of: window)

        let downloading = "Downloading Drakkar 0.1.3"
        try await s.step("Press Return to retry; drakkar.run offers 0.1.3, and half of it arrives") {
            s.user.pressInFocus("\r", [], in: window)
            updater.play(
                .found(offer, downloaded: false, userAsked: true),
                .downloadStarted(expected: offer.size),
                .downloaded(bytes: 76_200_000)
            )
        } expect: {
            let dialog = try s.ui.requireDialog(downloading, in: window)
            _ = try s.ui.label("76.2 MB of 141.4 MB", in: window, inside: dialog)
            _ = try s.ui.button("Quit", in: window, inside: dialog)
            try s.check(updater.checks == 3, "the retry's check", got: "\(updater.checks)")
            try s.check(updater.choices == [.install], "the download started at once", got: "\(updater.choices)")
        }
        await s.shot("downloading", of: window)

        let ready = "Drakkar 0.1.3 is ready"
        try await s.step("The rest arrives and is checked") {
            updater.play(.downloaded(bytes: (offer.size ?? 0) - 76_200_000), .ready(offer))
        } expect: {
            let dialog = try s.ui.requireDialog(ready, in: window)
            _ = try s.ui.label(
                "Downloaded and checked. Drakkar restarts and opens your projects.",
                in: window,
                inside: dialog
            )
            for button in ["Quit", "Restart to update"] { _ = try s.ui.button(button, in: window, inside: dialog) }
        }
        await s.shot("ready", of: window)

        try await s.step("Click Restart to update") {
            try s.user.press(
                try s.ui.button("Restart to update", in: window, inside: try s.ui.requireDialog(ready, in: window))
            )
        } expect: {
            try s.check(updater.restarts == 1, "the restart asked of the updater", got: "\(updater.restarts)")
        }
    }
}
#endif
