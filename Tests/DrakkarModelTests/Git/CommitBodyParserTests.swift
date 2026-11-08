import DrakkarModel
import Testing

struct CommitBodyParserTests {
    @Test(
        "The body leaves out the subject, joins the lines of a paragraph and keeps lists, trailers and blank lines",
        arguments: [
            ("Subject only", ""),
            ("Subject\n\n", ""),
            ("Subject\non two lines\n\nBody", "Body"),
            ("S\n\nOne\ntwo\n\n\nthree", "One two\n\n\nthree"),
            ("S\n\nList:\n- one\n  on\n* two\n1. three\n2) four", "List:\n- one on\n* two\n1. three\n2) four"),
            ("S\n\nText\nCo-authored-by: A <a@b.c>\nRefs: #1", "Text\nCo-authored-by: A <a@b.c>\nRefs: #1"),
            ("S\r\n\r\nWindows\r\nlines", "Windows lines"),
        ]
    )
    func body(message: String, body: String) {
        #expect(GitParser.commitBody(of: message) == body)
    }
}
