import DrakkarModel
import Testing

@Suite("A skill's file as the Settings page edits it")
struct AutomationSkillFileTests {
    private static let written = """
        ---
        name: read-logs
        description: Reading logs
        allowed-tools: Read
        hooks:
          stop: run
        ---

        Errors today.
        """

    @Test("The header's keys read apart from the text, and nothing changes unasked")
    func readsAndKeeps() {
        let file = AutomationSkillFile(text: Self.written)
        #expect(file["description"] == "Reading logs")
        #expect(file["about"] == "")
        #expect(file.body == "Errors today.")
        #expect(file.text == Self.written)
    }

    @Test("A file with CRLF line ends and a byte order mark reads its header as one with LF")
    func windowsLineEnds() {
        let file = AutomationSkillFile(text: "\u{FEFF}" + Self.written.replacing("\n", with: "\r\n"))
        #expect(file["description"] == "Reading logs")
        #expect(file.body == "Errors today.")
        #expect(file.text == Self.written)
    }

    @Test("Setting a key leaves every other line as written, and an empty value takes the key out")
    func setsKeys() {
        var file = AutomationSkillFile(text: Self.written)
        file["description"] = "Reading: logs"
        file["about"] = "Reads logs"
        #expect(file["description"] == "Reading: logs")
        #expect(file.text.contains("allowed-tools: Read\nhooks:\n  stop: run\n"))
        #expect(file.text.contains("description: \"Reading: logs\"\n"))
        #expect(file.text.contains("about: Reads logs\n"))
        file["about"] = ""
        file["hooks"] = ""
        #expect(!file.text.contains("about"))
        #expect(!file.text.contains("stop: run"))
    }

    @Test("The text changes under the header it has")
    func changesBody() {
        var file = AutomationSkillFile(text: Self.written)
        file.body = "New text."
        #expect(file.text.hasSuffix("---\n\nNew text."))
    }

    @Test("A file without a header is all text, until a key is set")
    func noHeader() {
        var file = AutomationSkillFile(text: "Only text.\n")
        #expect(file.body == "Only text.\n")
        #expect(file.text == "Only text.\n")
        file["description"] = "When"
        #expect(file.text == "---\ndescription: When\n---\nOnly text.\n")
    }

    @Test("A new skill's file names it")
    func newSkill() {
        #expect(AutomationSkillFile(name: "notes").text == "---\nname: notes\n---\n")
    }
}
