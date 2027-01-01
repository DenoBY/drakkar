import Testing

@testable import DrakkarModel

struct VisibleTextTests {
    @Test(arguments: [
        ("rm\u{200B} -rf", "rm\u{FFFD} -rf"),
        ("a\u{200C}b\u{200D}c", "a\u{FFFD}b\u{FFFD}c"),
        ("\u{FEFF}a\u{2060}b\u{00AD}c\u{3164}", "\u{FFFD}a\u{FFFD}b\u{FFFD}c\u{FFFD}"),
        ("a\u{E0041}b\u{E0101}", "a\u{FFFD}b\u{FFFD}"),
        ("one\u{2028}two", "one\u{FFFD}two"),
        ("a\u{202E}b\u{1B}\u{7F}", "a\u{FFFD}b\u{241B}\u{2421}"),
        ("1\u{FE0F}", "1\u{FFFD}"),
        ("👩\u{200D}rm", "👩\u{FFFD}rm"),
    ])
    func whatHidesIsShown(_ text: String, shown: String) {
        #expect(VisibleText.of(text) == shown)
    }

    @Test(arguments: ["ls -la\n\tb", "привет, ça va 日本語", "❤️ 👩‍💻 👩🏽‍💻 👁️‍🗨️ 🏳️‍🌈"])
    func whatIsSeenStays(_ text: String) {
        #expect(VisibleText.of(text) == text)
    }
}
