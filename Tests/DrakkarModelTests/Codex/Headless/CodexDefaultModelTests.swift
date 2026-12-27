import DrakkarModel
import Foundation
import Testing

@Suite("Default model of Codex without a terminal")
struct CodexDefaultModelTests {
    private static let listed: [JSONValue] = [["model": "m-1"], ["model": "m-2", "isDefault": true]]

    private func layer(_ source: String, model: String) -> JSONValue {
        ["name": ["type": .string(source)], "config": ["model": .string(model)]]
    }

    @Test("It is the one Codex marks, whatever model the user's own settings name: a run passes those by")
    func marked() {
        #expect(CodexDefaultModel.id(in: ["config": [:], "layers": []], listed: Self.listed) == "m-2")
        let users: JSONValue = ["config": ["model": "own"], "layers": [layer("user", model: "own")]]
        #expect(CodexDefaultModel.id(in: users, listed: Self.listed) == "m-2")
    }

    @Test("The machine's own settings and a provider the user chose bring their model")
    func configured() {
        let managed: JSONValue = [
            "config": ["model": "own"], "layers": [layer("user", model: "own"), layer("system", model: "theirs")],
        ]
        #expect(CodexDefaultModel.id(in: managed, listed: Self.listed) == "theirs")
        let provider: JSONValue = ["config": ["model": "own", "model_provider": "local"], "layers": []]
        #expect(CodexDefaultModel.id(in: provider, listed: Self.listed) == "own")
    }

    @Test("Answers that do not say leave it unknown")
    func unknown() {
        #expect(CodexDefaultModel.id(in: [:], listed: Self.listed) == nil)
        #expect(CodexDefaultModel.id(in: ["config": ["model": "own"], "layers": .null], listed: Self.listed) == nil)
        #expect(CodexDefaultModel.id(in: ["config": [:], "layers": []], listed: [["model": "m-1"]]) == nil)
    }
}
