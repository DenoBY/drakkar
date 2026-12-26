import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Scratch's permission mode of each agent in settings.json")
struct ScratchModesStepTests {
    @Test("The one mode of version 1 is Claude's, Codex starts with Manual, nothing else changes; the old file is kept")
    func upgrade() async throws {
        let temp = try TempFolder()
        let old = #"{"cursor":"bar","scratch":{"folder":"~/Notes","permissionMode":"plan"}}"#
        let file = try temp.write(old, to: "settings.json")
        let store = FileSettingsStore(file: file)
        var settings = await store.load()
        #expect(settings.cursor == .bar)
        #expect(settings.scratch.folder == "~/Notes")
        #expect(settings.scratch[permissionModeOf: .claude] == ClaudePermissionMode.plan.id)
        #expect(settings.scratch[permissionModeOf: .codex] == .manual)

        settings.scratch[permissionModeOf: .codex] = CodexPermissionMode.askOutsideFolder.id
        try await store.save(settings)
        #expect(await FileSettingsStore(file: file).load() == settings)
        let kept = temp.url.appending(path: "settings.v1.json")
        #expect(try String(contentsOf: kept, encoding: .utf8) == old)
    }

    @Test(
        "A file without that mode goes through the step as it is",
        arguments: [#"{"cursor":"bar"}"#, #"{"scratch":{"folder":"/s"}}"#, #"{"scratch":3}"#]
    )
    func withoutMode(text: String) throws {
        let file = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(ScratchModesStep.upgraded(file) == file)
    }
}
