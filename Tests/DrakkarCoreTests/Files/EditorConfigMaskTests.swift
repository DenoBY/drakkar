import DrakkarCore
import Testing

struct EditorConfigMaskTests {
    private func expect(
        _ mask: String,
        takes yes: [String],
        not no: [String] = [],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let compiled = try #require(EditorConfigMask(mask), sourceLocation: sourceLocation)
        for path in yes { #expect(compiled.matches(path), "\(mask) takes \(path)", sourceLocation: sourceLocation) }
        for path in no { #expect(!compiled.matches(path), "\(mask) refuses \(path)", sourceLocation: sourceLocation) }
    }

    @Test("A mask without a slash looks at the name at any depth")
    func nameAtAnyDepth() throws {
        try expect("*", takes: ["a", "src/a.py", ".hidden"])
        try expect("*.py", takes: ["a.py", "src/deep/a.py"], not: ["a.pyc", "a.py/b"])
        try expect("Makefile", takes: ["Makefile", "src/Makefile"], not: ["Makefile2", "makefile"])
    }

    @Test("A mask with a slash starts at the folder of the file")
    func fromTheFolder() throws {
        try expect("src/*.py", takes: ["src/a.py"], not: ["a.py", "src/deep/a.py", "other/src/a.py"])
        try expect("/a.py", takes: ["a.py"], not: ["src/a.py"])
    }

    @Test("* stays in a folder, ** crosses folders")
    func stars() throws {
        try expect("a*z", takes: ["az", "abcz", "x/abcz"], not: ["a/z"])
        try expect("src/**", takes: ["src/a", "src/b/c"], not: ["a"])
        try expect("src/**.py", takes: ["src/a.py", "src/b/c.py"], not: ["a.py"])
        try expect("***.py", takes: ["a.py", "b/a.py"])
    }

    @Test("**/ may take no folder at all")
    func starsAcrossFolders() throws {
        try expect("a/**/z", takes: ["a/z", "a/b/z", "a/b/c/z"], not: ["az", "a/bz"])
        try expect("**/z", takes: ["z", "a/z"], not: ["az"])
    }

    @Test("? takes one character, not a slash")
    func question() throws {
        try expect("a?c", takes: ["abc"], not: ["ac", "abbc", "a/c"])
    }

    @Test("[…] takes one of its characters; ! and ^ turn it around")
    func sets() throws {
        try expect("[abc].py", takes: ["a.py", "c.py"], not: ["d.py", "ab.py"])
        try expect("[a-c]1", takes: ["b1"], not: ["d1", "-1"])
        try expect("[!a-c]1", takes: ["d1"], not: ["b1"])
        try expect("[^a]1", takes: ["b1"], not: ["a1"])
        try expect("x/[!a]", takes: ["x/b"], not: ["x//"])
    }

    @Test("A [ that does not close, or has a slash inside, is literal")
    func literalBracket() throws {
        try expect("[ab", takes: ["[ab"], not: ["a"])
        try expect("[a/b]", takes: ["[a/b]"], not: ["a", "b"])
    }

    @Test("{a,b} takes either, nested too and with an empty choice")
    func braces() throws {
        try expect("*.{js,ts}", takes: ["a.js", "b/a.ts"], not: ["a.py", "a.{js,ts}"])
        try expect("{a,{b,c}}1", takes: ["a1", "b1", "c1"], not: ["d1"])
        try expect("a{,b}c", takes: ["ac", "abc"], not: ["abbc"])
        try expect("{src,lib}/*.py", takes: ["src/a.py", "lib/a.py"], not: ["x/a.py"])
        try expect("{**/a,b}", takes: ["x/a", "a", "b"], not: ["x/b"])
    }

    @Test("{ without a comma or without its } is literal")
    func literalBraces() throws {
        try expect("{single}.b", takes: ["{single}.b"], not: ["single.b"])
        try expect("{}.b", takes: ["{}.b"], not: [".b"])
        try expect("{open.b", takes: ["{open.b"])
        try expect("close}.b", takes: ["close}.b"])
        try expect("{a,{b}}", takes: ["a", "{b}"], not: ["b"])
    }

    @Test("{1..3} takes the whole numbers of the range")
    func numbers() throws {
        try expect("{3..12}", takes: ["3", "9", "12"], not: ["2", "13", "06", "a"])
        try expect("{-2..2}", takes: ["-2", "0", "2"], not: ["-3", "3"])
        try expect("{5..1}", takes: ["1", "5"], not: ["6"])
        try expect("v{1..3}.txt", takes: ["v2.txt"], not: ["v4.txt", "v.txt"])
    }

    @Test("\\ makes the next character literal")
    func escape() throws {
        try expect("\\*.py", takes: ["*.py"], not: ["a.py"])
        try expect("\\{a,b\\}", takes: ["{a,b}"], not: ["a"])
        try expect("\\[a]", takes: ["[a]"], not: ["a"])
        try expect("a\\", takes: ["a\\"])
    }

    @Test("A mask too long or nested too deep matches nothing")
    func refused() {
        #expect(EditorConfigMask(String(repeating: "a", count: 5000)) == nil)
        let nested = String(repeating: "{a,", count: 100) + String(repeating: "}", count: 100)
        #expect(EditorConfigMask(nested) == nil)
    }

    @Test("A mask made to take forever on backtracking answers at once")
    func noBacktracking() throws {
        let mask = try #require(EditorConfigMask(String(repeating: "*a", count: 500) + "b"))
        #expect(!mask.matches(String(repeating: "a", count: 2000)))
    }
}
