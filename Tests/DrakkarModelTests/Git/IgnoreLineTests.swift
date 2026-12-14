import DrakkarModel
import Foundation
import Testing

struct IgnoreLineTests {
    @Test("The line names exactly the path from the repository's root: a file, a folder with / at the end, nested")
    func exactLine() {
        #expect(IgnoreLine.exact("scratch.py") == "/scratch.py")
        #expect(IgnoreLine.exact("notes", isFolder: true) == "/notes/")
        #expect(IgnoreLine.exact("web/tmp/out.log") == "/web/tmp/out.log")
        #expect(IgnoreLine.exact("web/cache/", isFolder: true) == "/web/cache/")
    }

    @Test("Characters git reads as a pattern are escaped, so the line matches only that name")
    func escapesPatterns() {
        #expect(IgnoreLine.exact("routes/[id].ts") == "/routes/\\[id].ts")
        #expect(IgnoreLine.exact("#notes") == "/\\#notes")
        #expect(IgnoreLine.exact("a*b?") == "/a\\*b\\?")
        #expect(IgnoreLine.exact("trailing ") == "/trailing\\ ")
    }

    @Test("A path with a line break has no line: it would add lines of its own to the file")
    func refusesLineBreaks() {
        #expect(IgnoreLine.exact("notes\n*") == nil)
        #expect(IgnoreLine.exact("notes\r") == nil)
        #expect(IgnoreLine.exact("a\r\nb", isFolder: true) == nil)
    }

    @Test("The line goes at the end, after a line break when the file has none at its end; a new file gets just it")
    func appends() {
        #expect(IgnoreLine.appending("/a", to: "") == "/a\n")
        #expect(IgnoreLine.appending("/a", to: "build/\n") == "build/\n/a\n")
        #expect(IgnoreLine.appending("/a", to: "build/") == "build/\n/a\n")
        #expect(IgnoreLine.appending("/a", to: "# mine\n\n") == "# mine\n\n/a\n")
    }

    @Test("A line naming the same entry is not written again: x, /x, x/ and /x/ are one; trailing spaces aside")
    func repeatIsNotWritten() {
        #expect(IgnoreLine.appending("/a", to: "x\n/a\n") == nil)
        #expect(IgnoreLine.appending("/a", to: "/a  \n") == nil)
        #expect(IgnoreLine.appending("/a", to: "/a") == nil)
        #expect(IgnoreLine.appending("/a", to: "/a/\n") == nil)
        #expect(IgnoreLine.appending("/a/", to: "a\n") == nil)
        #expect(IgnoreLine.appending("/a/", to: "/ab/\n/b/a/\n") == "/ab/\n/b/a/\n/a/\n")
        // An escaped trailing space is part of the name.
        #expect(IgnoreLine.appending("/a", to: "/a\\ \n") == "/a\\ \n/a\n")
    }

    @Test("The entry of a line drops its anchor, a folder's slash, a carriage return and the spaces git drops")
    func entries() {
        let lines = ["x", "/x", "x/", "/x/", "/x/  ", "/x\r"]
        #expect(lines.map(IgnoreLine.entry(of:)) == Array(repeating: "x", count: lines.count))
        #expect(IgnoreLine.entry(of: "/web/x\\ ") == "web/x\\ ")
    }

    @Test("A file with CRLF lines gets the line with CRLF, and its own CRLF line counts as the same")
    func keepsCRLF() {
        #expect(IgnoreLine.appending("/a", to: "build/\r\n") == "build/\r\n/a\r\n")
        #expect(IgnoreLine.appending("/a", to: "build/\r\n/a\r\n") == nil)
    }

    @Test("check-ignore -v gives the rule of each path; one nothing ignores, a negated match and garbage give none")
    func parsesRules() {
        let output = ".git/info/exclude\u{0}7\u{0}/notes/\u{0}notes\u{0}.gitignore\u{0}1\u{0}build/\u{0}build/b\u{0}"
        #expect(
            GitParser.ignoreRules(output) == [
                "notes": IgnoreRule(source: ".git/info/exclude", line: 7, pattern: "/notes/"),
                "build/b": IgnoreRule(source: ".gitignore", line: 1, pattern: "build/"),
            ]
        )
        #expect(GitParser.ignoreRules("\u{0}\u{0}\u{0}sub\u{0}").isEmpty)
        #expect(GitParser.ignoreRules(".gitignore\u{0}2\u{0}!/notes/\u{0}notes\u{0}").isEmpty)
        #expect(GitParser.ignoreRules("").isEmpty)
        #expect(GitParser.ignoreRules("garbage").isEmpty)
    }
}
