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

    @Test("A title takes its number after a space")
    func title() {
        #expect(NumberedName.free("New group", separator: " ") { _ in false } == "New group")
        #expect(NumberedName.free("New group", separator: " ") { $0 == "New group" } == "New group 2")
        let taken: Set = ["New group", "New group 2"]
        #expect(NumberedName.free("New group", separator: " ") { taken.contains($0) } == "New group 3")
    }

    @Test("Names taken whatever their case: the caller folds what it is asked, the name keeps its case")
    func caseBlind() {
        let taken: Set = ["review", "review 2"]
        #expect(NumberedName.free("Review", separator: " ") { taken.contains($0.lowercased()) } == "Review 3")
        #expect(NumberedName.free("Untitled", separator: " ") { taken.contains($0.lowercased()) } == "Untitled")
    }
}
