import Testing

@testable import DrakkarModel

@Suite struct BracketedPasteTests {
    @Test(arguments: [
        ("Fix it", "Fix it"),
        ("a\r\nb\rc\nd\te", "a\nb\nc\nd\te"),
        ("end\u{1B}[201~\r\u{3}", "end[201~\n"),
        ("Привет 👩‍💻", "Привет 👩‍💻"),
    ])
    func textStaysInsideOnePaste(_ text: String, _ pasted: String) {
        #expect(BracketedPaste.bytes(of: text) == Array("\u{1B}[200~\(pasted)\u{1B}[201~".utf8))
    }
}
