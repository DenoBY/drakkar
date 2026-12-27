import DrakkarModel
import Foundation
import Testing

@Suite("Default model of Codex in Ask")
struct CodexDefaultModelTests {
    private static let listed: [JSONValue] = [["model": "m-1"], ["model": "m-2", "isDefault": true]]

    @Test("The user's settings choose it, else it is the one Codex marks")
    func chosen() {
        #expect(CodexDefaultModel.id(in: ["config": ["model": "own"]], listed: Self.listed) == "own")
        #expect(CodexDefaultModel.id(in: ["config": ["model": .null]], listed: Self.listed) == "m-2")
        #expect(CodexDefaultModel.id(in: ["config": [:]], listed: Self.listed) == "m-2")
    }

    @Test("Answers that do not say leave it unknown")
    func unknown() {
        #expect(CodexDefaultModel.id(in: [:], listed: Self.listed) == nil)
        #expect(CodexDefaultModel.id(in: ["config": [:]], listed: [["model": "m-1"]]) == nil)
    }
}
