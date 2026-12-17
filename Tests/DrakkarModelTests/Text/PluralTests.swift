import Testing

@testable import DrakkarModel

@Suite("plural")
struct PluralTests {
    @Test("One takes the singular, any other count the plural")
    func counts() {
        #expect(plural(1, "line") == "1 line")
        #expect(plural(0, "line") == "0 lines")
        #expect(plural(3, "line") == "3 lines")
        #expect(plural(1, "copy", "copies") == "1 copy")
        #expect(plural(2, "copy", "copies") == "2 copies")
    }
}
