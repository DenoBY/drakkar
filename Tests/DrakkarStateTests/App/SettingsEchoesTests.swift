import DrakkarCore
import Testing

@testable import DrakkarState

@Suite("Settings echoes")
struct SettingsEchoesTests {
    private func settings(flow: String) -> Settings {
        var settings = Settings()
        settings.defaultFlow = flow
        return settings
    }

    /// Which of `received`, in order, are applied after `saved`.
    private func applied(saved: [String], received: [String]) -> [Bool] {
        var echoes = SettingsEchoes()
        for flow in saved { echoes.saved(settings(flow: flow)) }
        return received.map { echoes.shouldApply(settings(flow: $0)) }
    }

    @Test("The echo of a save a later save replaced is skipped; the last one is applied")
    func skipsEchoOfReplacedSave() {
        #expect(applied(saved: ["a", "b"], received: ["a", "b", "a"]) == [false, true, true])
    }

    @Test("One echo settles the saves before it, which the stream may have dropped")
    func droppedEchoes() {
        #expect(applied(saved: ["a", "b"], received: ["b", "a"]) == [true, true])
    }

    @Test("Settings this app did not save are applied, also while its own echoes are due")
    func changeFromElsewhere() {
        #expect(applied(saved: ["a"], received: ["outside", "a"]) == [true, true])
    }
}
