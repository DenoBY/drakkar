import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import SwiftUI
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// The sounds ▶ played.
@MainActor
private final class Played {
    var sounds: [NotificationSound] = []
}

/// Settings › Notifications: the rows, A server among them, and ▶ after each sound.
@MainActor
@Suite("Settings › Notifications")
struct NotificationsPageTests {
    @Test("The rows go needs you, finishes, project, terminal, git, server, Drakkar, each with its subtitle")
    func rows() {
        #expect(
            NoticeCategory.settingsOrder == [
                .needsYou, .finished, .projectChanged, .terminal, .gitReview, .server, .app,
            ]
        )
        #expect(Set(NoticeCategory.settingsOrder) == Set(NoticeCategory.allCases))
        #expect(NoticeCategory.server.settingsTitle == "A server")
        let outOfSight = " In the window, only for a tab you are not looking at."
        #expect(
            NoticeCategory.settingsOrder.map(\.settingsExplanation) == [
                "A permission prompt, a question or a usage limit." + outOfSight,
                "Done or failed, and a workspace setup that failed." + outOfSight,
                "Workspaces, Backlog, Flows, workspace settings.",
                "OSC 9 and 777, the bell, a command that ran over 30\u{00A0}s." + outOfSight,
                "Push, pull, merge and update results; Review actions.",
                "Lost or back online, update failed, sign-in expired, a workspace lost, a copy left on another machine.",
                "Hook server, updates, teardown.",
            ]
        )
        #expect(SettingsKey.notice(.server) == .notifyServer)
        #expect(SettingsKey.notifyServer.entry.label == "A server")
        #expect(SettingsKey.notifyServer.entry.page == .notifications)
    }

    /// The page in a window, its SwiftUI tree open to accessibility as VoiceOver opens it.
    private struct Page {
        let model: SettingsModel
        let window: OffscreenWindow
        let bench: BenchProject

        /// The element `label` once `holds` says it is as wanted: a change of the settings is saved, then drawn.
        func element(_ label: String, once holds: (Element) -> Bool) async -> Element? {
            for _ in 0..<200 {
                if let found = element(label), holds(found) { return found }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return element(label)
        }

        /// The element of the page VoiceOver reads as `label`: SwiftUI's answer by selector, so it is asked through
        /// `AnyObject`.
        func element(_ label: String) -> Element? {
            window.contentView?.layoutSubtreeIfNeeded()
            var queue: [AnyObject] = window.contentView.map { [$0] } ?? []
            var seen = Set<ObjectIdentifier>()
            while !queue.isEmpty {
                let object = queue.removeFirst()
                guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
                if (object.accessibilityLabel?() ?? nil) == label { return Element(object: object) }
                queue += ((object.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
            }
            return nil
        }
    }

    /// An element of the page's accessibility tree.
    private struct Element {
        let object: AnyObject

        var isEnabled: Bool { object.isAccessibilityEnabled?() ?? true }

        func press() -> Bool { object.accessibilityPerformPress?() ?? false }
    }

    private func page(playing played: Played) throws -> Page {
        let bench = try BenchProject(name: "notifications-page")
        let app = AppStore(
            services: bench.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        let model = SettingsModel(
            app: app,
            updates: AppUpdates(updater: NoUpdates(), currentVersion: "0.1.0", app: app),
            languages: LanguageServersStore(scanner: NoLanguageServers()),
            settingsPath: "~/settings.json",
            actions: .quiet { played.sounds.append($0) }
        )
        let view = NSHostingView(rootView: NotificationsPage(model: model))
        view.frame = NSRect(x: 0, y: 0, width: 760, height: 720)
        let window = OffscreenWindow(size: view.frame.size, styleMask: [.borderless])
        window.contentView = view
        // As VoiceOver asks: a hosting view builds its accessibility tree only then.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true),
            with: "AXEnhancedUserInterface" as NSString
        )
        return Page(model: model, window: window, bench: bench)
    }

    @Test("▶ after a row's sound plays that sound; with None, or the row shown nowhere, it is off")
    func playButton() async throws {
        let played = Played()
        let page = try page(playing: played)
        defer { page.bench.remove() }
        // A server starts with no sound.
        let silent = try #require(page.element("A server: Play"))
        #expect(!silent.isEnabled)
        #expect(page.model.settings.notifications[.server].sound == NotificationSound.none)

        page.model.update { $0.notifications[.server].sound = .system("Pop") }
        let play = try #require(await page.element("A server: Play") { $0.isEnabled })
        #expect(play.isEnabled)
        #expect(play.press())
        #expect(played.sounds == [.system("Pop")])

        // Ping of An agent needs you plays Ping, not the server's Pop.
        #expect(try #require(page.element("An agent needs you: Play")).press())
        #expect(played.sounds == [.system("Pop"), .system("Ping")])

        page.model.update { $0.notifications.setShown(false, for: .server) }
        let off = try #require(await page.element("A server: Play") { !$0.isEnabled })
        #expect(!off.isEnabled)
        #expect(!off.press())
        #expect(played.sounds.count == 2)
    }
}
