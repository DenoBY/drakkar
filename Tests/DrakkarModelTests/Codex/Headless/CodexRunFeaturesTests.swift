import Testing

@testable import DrakkarModel

@Suite("Codex's features in a run")
struct CodexRunFeaturesTests {
    @Test("Everything on that a run does not need goes off, a feature nobody here knows too; hooks are the frame's")
    func turnedOff() {
        let told: [JSONValue] = [
            ["name": "shell_tool", "enabled": true, "defaultEnabled": true],
            ["name": "apps", "enabled": true, "defaultEnabled": true],
            ["name": "brand_new", "enabled": true, "defaultEnabled": true],
            ["name": "off_by_user", "enabled": false, "defaultEnabled": true],
            ["name": "on_by_user", "enabled": true, "defaultEnabled": false],
            ["name": "unfinished", "enabled": false, "defaultEnabled": false],
            ["name": "hooks", "enabled": true, "defaultEnabled": true],
        ]
        #expect(CodexRunFeatures.turnedOff(of: told) == ["apps", "brand_new", "off_by_user", "on_by_user"])
    }
}
