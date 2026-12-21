import Foundation
import Testing

@testable import DrakkarCore

@Suite("Appcast")
struct AppcastTests {
    private static let system = "26.1.0"

    private static func item(_ version: String, _ more: String = "", enclosure: String? = nil) -> String {
        let enclosure = enclosure ?? "<enclosure url=\"https://dl.drakkar.run/Drakkar-\(version).dmg\" length=\"1\"/>"
        return """
            <item><title>Drakkar \(version)</title><sparkle:version>\(version)</sparkle:version>
            <description>&lt;h3&gt;Fixed&lt;/h3&gt;</description>\(more)\(enclosure)</item>
            """
    }

    private static func appcast(_ items: String...) throws -> Appcast {
        let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
            <title>Drakkar</title>\(items.joined())</channel></rss>
            """
        return try #require(Appcast(xml: Data(xml.utf8)))
    }

    private static func newest(_ appcast: Appcast, over version: String, skipped: String? = nil) -> String? {
        appcast.newest(over: version, skipped: skipped, system: system)
    }

    @Test("The newest release over a version, number by number, whatever their order")
    func newest() throws {
        let appcast = try Self.appcast(Self.item("0.9.0"), Self.item("0.10.0"), Self.item("0.4.1"))
        #expect(Self.newest(appcast, over: "0.4.0") == "0.10.0")
        #expect(Self.newest(appcast, over: "0.10.0") == nil)
        #expect(Self.newest(appcast, over: "0.11.0") == nil)
    }

    @Test("A release for a newer macOS is left out", arguments: [("26.0", true), ("26.1.0", true), ("27.0", false)])
    func minimumSystem(minimum: String, isOffered: Bool) throws {
        let more = "<sparkle:minimumSystemVersion>\(minimum)</sparkle:minimumSystemVersion>"
        let appcast = try Self.appcast(Self.item("0.5.0", more))
        #expect((Self.newest(appcast, over: "0.4.0") != nil) == isOffered)
    }

    @Test("The version the user skipped is left out, and a newer one is not")
    func skipped() throws {
        let appcast = try Self.appcast(Self.item("0.5.0"))
        #expect(Self.newest(appcast, over: "0.4.0", skipped: "0.5.0") == nil)
        #expect(Self.newest(appcast, over: "0.4.0", skipped: "0.4.5") == "0.5.0")
    }

    @Test(
        "A release Sparkle may leave out, or without a download, is left out",
        arguments: [
            "<sparkle:channel>beta</sparkle:channel>",
            "<sparkle:phasedRolloutInterval>86400</sparkle:phasedRolloutInterval>",
            "<sparkle:minimumAutoupdateVersion>0.4.0</sparkle:minimumAutoupdateVersion>",
            "<sparkle:informationalUpdate/>",
        ]
    )
    func conditional(condition: String) throws {
        let appcast = try Self.appcast(Self.item("0.5.0", condition), Self.item("0.6.0", enclosure: ""))
        #expect(Self.newest(appcast, over: "0.4.0") == nil)
    }

    @Test("What is not an appcast is not read", arguments: ["", "<html><body>Sign in</body></html>", "<rss><channel>"])
    func notAnAppcast(text: String) {
        #expect(Appcast(xml: Data(text.utf8)) == nil)
    }
}
