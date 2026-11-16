import DrakkarCore
import Foundation
import Testing

@Suite("Notification settings")
struct NotificationSettingsTests {
    private func decode(_ json: String) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    }

    private func object(_ settings: Settings) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
    }

    @Test("Without the key every category starts with its defaults")
    func defaults() throws {
        let notifications = try decode(#"{"cursor": "block"}"#).notifications
        #expect(notifications == NotificationSettings())
        #expect(notifications[.needsYou] == NoticeCategorySettings(inWindow: true, macOS: true, sound: .system("Ping")))
        #expect(
            notifications[.finished] == NoticeCategorySettings(inWindow: true, macOS: true, sound: .system("Glass"))
        )
        let windowOnly = NoticeCategorySettings(inWindow: true, macOS: false, sound: .none)
        #expect(notifications[.projectChanged] == windowOnly)
        #expect(notifications[.gitReview] == windowOnly)
        let windowAndMacOS = NoticeCategorySettings(inWindow: true, macOS: true, sound: .none)
        #expect(notifications[.terminal] == windowAndMacOS)
        #expect(notifications[.server] == windowAndMacOS)
        #expect(notifications[.app] == windowAndMacOS)
        #expect(notifications.soundFiles.isEmpty)
    }

    @Test("Both old switches off turn their categories off in the window and macOS; the others keep defaults")
    func oldSwitchesOff() throws {
        let settings = try decode(#"{"notifyWhenNeedsYou": false, "notifyWhenFinished": false, "dockBadge": false}"#)
        for category in [NoticeCategory.needsYou, .finished] {
            #expect(!settings.notifications[category].inWindow)
            #expect(!settings.notifications[category].macOS)
            #expect(settings.notifications[category].sound == NoticeCategorySettings.defaults(of: category).sound)
        }
        #expect(settings.notifications[.terminal] == NoticeCategorySettings.defaults(of: .terminal))
        #expect(!settings.notifications.isShown(.needsYou) && !settings.notifications.isShown(.finished))
        #expect(!settings.dockBadge)
    }

    @Test("Old switches are read only into a file without the categories and are not written back")
    func oldSwitchesMigrate() throws {
        let old = try decode(#"{"notifyWhenNeedsYou": true, "notifyWhenFinished": false}"#)
        #expect(old.notifications[.needsYou].inWindow && old.notifications[.needsYou].macOS)
        #expect(!old.notifications[.finished].inWindow && !old.notifications[.finished].macOS)
        let saved = try object(old)
        #expect(saved["notifyWhenNeedsYou"] == nil && saved["notifyWhenFinished"] == nil)
        #expect(saved["notifications"] != nil)

        let new = try decode(#"{"notifyWhenFinished": false, "notifications": {"terminal": {"macOS": false}}}"#)
        #expect(new.notifications[.finished] == NoticeCategorySettings.defaults(of: .finished))
        #expect(!new.notifications[.terminal].macOS && new.notifications[.terminal].inWindow)
    }

    @Test("A file from before the server category gives it Drakkar's settings, and writes it back on its own")
    func serverFromApp() throws {
        let old = try decode(#"{"notifications": {"app": {"inWindow": true, "macOS": false, "sound": "Tink"}}}"#)
        let app = NoticeCategorySettings(inWindow: true, macOS: false, sound: .system("Tink"))
        #expect(old.notifications[.app] == app)
        #expect(old.notifications[.server] == app)
        let saved = try #require(try object(old)["notifications"] as? [String: Any])
        #expect(saved["server"] != nil)

        let own = try decode(#"{"notifications": {"app": {"macOS": false}, "server": {"sound": "Pop"}}}"#)
        let pop = NoticeCategorySettings(inWindow: true, macOS: true, sound: .system("Pop"))
        #expect(own.notifications[.server] == pop)
        #expect(!own.notifications[.app].macOS)
    }

    @Test("Sounds are a name, a file path or none; the user's files are kept in order")
    func soundFiles() throws {
        let settings = try decode(
            """
            {"notifications": {
              "needsYou": {"sound": "/Users/me/Sounds/ding.aiff"},
              "finished": {"sound": "none"},
              "gitReview": {"sound": "Tink"},
              "soundFiles": ["/Users/me/Sounds/ding.aiff", "/Users/me/Sounds/bell.wav"]
            }}
            """
        )
        #expect(settings.notifications[.needsYou].sound == .file("/Users/me/Sounds/ding.aiff"))
        #expect(settings.notifications[.finished].sound == NotificationSound.none)
        #expect(settings.notifications[.gitReview].sound == .system("Tink"))
        #expect(settings.notifications.soundFiles == ["/Users/me/Sounds/ding.aiff", "/Users/me/Sounds/bell.wav"])
    }

    @Test("Broken values keep their category's default; the rest is read")
    func tolerant() throws {
        let notifications = try decode(
            """
            {"notifications": {
              "needsYou": {"inWindow": "yes", "macOS": false, "sound": ""},
              "finished": 3,
              "app": {"sound": 7, "inWindow": false},
              "future": {"inWindow": false},
              "soundFiles": "ding"
            }}
            """
        ).notifications
        var expected = NotificationSettings()
        expected[.needsYou].macOS = false
        expected[.app].inWindow = false
        // A file without the server category gives it Drakkar's.
        expected[.server].inWindow = false
        #expect(notifications == expected)
    }

    @Test("Changed categories and sound files decode back to the same value")
    func roundTrip() throws {
        var settings = Settings()
        settings.notifications[.needsYou].sound = .file("/Users/me/Sounds/ding.aiff")
        settings.notifications[.finished].sound = .none
        settings.notifications[.projectChanged].macOS = true
        settings.notifications[.gitReview].inWindow = false
        settings.notifications[.terminal].sound = .system("Ping")
        settings.notifications[.app].macOS = false
        settings.notifications.soundFiles = ["/Users/me/Sounds/ding.aiff"]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data) == settings)
        let categories = try #require(try object(settings)["notifications"] as? [String: Any])
        let needsYou = try #require(categories["needsYou"] as? [String: Any])
        #expect(needsYou["sound"] as? String == "/Users/me/Sounds/ding.aiff")
        #expect((categories["finished"] as? [String: Any])?["sound"] as? String == "none")
    }

    @Test("Showing a category sets the window and macOS together; it reads shown while either is on")
    func shown() {
        var settings = Settings()
        settings.notifications.setShown(false, for: .finished)
        #expect(!settings.notifications[.finished].inWindow && !settings.notifications[.finished].macOS)
        settings.notifications[.finished].macOS = true
        #expect(settings.notifications.isShown(.finished))
        #expect(settings.notifications.isShown(.needsYou))
    }
}
