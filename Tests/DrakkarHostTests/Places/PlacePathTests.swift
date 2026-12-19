import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

struct PlacePathTests {
    let home = URL(filePath: "/home/dev", directoryHint: .isDirectory)

    @Test
    func aPlaceIsAnAbsolutePathOrOneUnderTheHome() throws {
        #expect(try PlaceKeeper.resolve("~", home: home).path(percentEncoded: false) == "/home/dev/")
        #expect(try PlaceKeeper.resolve("~/", home: home).path(percentEncoded: false) == "/home/dev/")
        #expect(try PlaceKeeper.resolve("~/a/../b", home: home).path(percentEncoded: false) == "/home/dev/b/")
        #expect(try PlaceKeeper.resolve("/srv/x", home: home).path(percentEncoded: false) == "/srv/x/")
        for text in ["", "projects/x", "~dev/x", "/a\0b", "~/a\0b"] {
            #expect(throws: PlaceRefusal.invalidPath) { try PlaceKeeper.resolve(text, home: home) }
        }
    }
}
