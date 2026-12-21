import DrakkarModel
import Testing

@Suite("JSONText")
struct JSONTextTests {
    @Test("A string is quoted with its quotes, backslashes and line breaks escaped, slashes kept")
    func quoted() {
        #expect(JSONText.quoted("") == #""""#)
        #expect(JSONText.quoted("plain") == #""plain""#)
        #expect(JSONText.quoted(#"say "hi" \ now"#) == #""say \"hi\" \\ now""#)
        #expect(JSONText.quoted("a/b\nc") == #""a/b\nc""#)
        #expect(JSONText.quoted("naïve ✓") == #""naïve ✓""#)
    }
}
