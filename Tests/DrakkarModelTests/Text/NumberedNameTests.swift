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

    @Test("A name that always carries its number starts from the one given")
    func numbered() {
        #expect(NumberedName.numbered("setup-trial", from: 1) { _ in false } == "setup-trial-1")
        let taken: Set = ["setup-trial-1", "setup-trial-2", "setup-trial-4"]
        #expect(NumberedName.numbered("setup-trial", from: 1) { taken.contains($0) } == "setup-trial-3")
        #expect(NumberedName.numbered("ws", from: 4) { _ in false } == "ws-4")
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
