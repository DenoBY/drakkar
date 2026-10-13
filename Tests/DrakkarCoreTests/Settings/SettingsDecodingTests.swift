import DrakkarCore
import Foundation
import Testing

@Suite("Settings decoding")
struct SettingsDecodingTests {
    private func decode(_ json: String) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    }

    @Test("An empty object gives the defaults")
    func emptyObject() throws {
        #expect(try decode("{}") == Settings())
    }

    @Test("Saved settings decode back to the same value")
    func roundTrip() throws {
        var settings = Settings()
        settings.onStart = .welcome
        settings.claudePath = "/opt/claude"
        settings.cursor = .bar
        settings.scrollbackLines = 500
        settings.keymap = ["newTab": "cmd+t"]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data) == settings)
    }

    @Test("Missing keys, wrong types and unknown cases keep their defaults; the rest is read")
    func tolerant() throws {
        let settings = try decode(
            """
            {
              "onStart": "somewhereNew",
              "scrollbackLines": "many",
              "cursor": "underline",
              "terminalFontSize": 15,
              "futureSetting": {"nested": true},
              "keymap": {"newTab": "cmd+t"}
            }
            """
        )
        var expected = Settings()
        expected.cursor = .underline
        expected.terminalFontSize = 15
        expected.keymap = ["newTab": "cmd+t"]
        #expect(settings == expected)
    }

    @Test("An explicit null clears an optional setting")
    func nullClearsOptional() throws {
        #expect(try decode(#"{"claudePath": null, "shell": "/bin/zsh"}"#).claudePath == nil)
        #expect(try decode(#"{"shell": "/bin/zsh"}"#).shell == "/bin/zsh")
    }

    @Test("Data that is not an object fails")
    func notAnObject() {
        #expect(throws: DecodingError.self) { try decode("[1, 2]") }
    }
}
