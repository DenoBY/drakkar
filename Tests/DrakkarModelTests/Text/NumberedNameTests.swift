import Testing

@testable import DrakkarModel

@Suite("NumberedName")
struct NumberedNameTests {
    @Test("A free name stays, a taken one gets the first free number from 2")
    func free() {
        #expect(NumberedName.free("dev") { _ in false } == "dev")
        #expect(NumberedName.free("dev") { $0 == "dev" } == "dev-2")
        #expect(NumberedName.free("dev") { ["dev", "dev-2", "dev-3"].contains($0) } == "dev-4")
        #expect(NumberedName.free("dev") { ["dev", "dev-3"].contains($0) } == "dev-2")
    }
}
