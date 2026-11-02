import DrakkarCore
import Testing

struct EditorConfigFileTests {
    @Test("root = true counts only before the first section, in any case")
    func root() {
        #expect(EditorConfigFile(parsing: "root = true\n[*]\n").isRoot)
        #expect(EditorConfigFile(parsing: "ROOT = TRUE\n").isRoot)
        #expect(!EditorConfigFile(parsing: "root = false\n").isRoot)
        #expect(!EditorConfigFile(parsing: "[*]\nroot = true\n").isRoot)
    }

    @Test("Comments, junk lines and properties before a section are skipped")
    func skippedLines() {
        let file = EditorConfigFile(
            parsing: """
                indent_size = 8
                # comment
                ; comment too
                [*]
                nonsense
                = 3
                indent_size =
                indent_style = tab
                """
        )
        #expect(file.properties(forPath: "a.py") == ["indent_style": "tab"])
    }

    @Test("A byte order mark and CRLF line ends change nothing")
    func byteOrderMarkAndCRLF() {
        let file = EditorConfigFile(parsing: "\u{FEFF}root = true\r\n[*]\r\nindent_size = 2\r\n")
        #expect(file.isRoot)
        #expect(file.properties(forPath: "a.py") == ["indent_size": "2"])
    }

    @Test("Names go to lower case, values keep theirs; there are no comments inside a line")
    func namesAndValues() {
        let file = EditorConfigFile(parsing: "[*]\nIndent_Style = TAB\ncharset = utf-8 # no\n")
        #expect(file.properties(forPath: "a") == ["indent_style": "TAB", "charset": "utf-8 # no"])
    }

    @Test("A later section wins over an earlier one; sections that do not match say nothing")
    func sectionOrder() {
        let file = EditorConfigFile(
            parsing: """
                [*]
                indent_size = 4
                end_of_line = lf
                [*.py]
                indent_size = 2
                [*.js]
                end_of_line = crlf
                """
        )
        #expect(file.properties(forPath: "src/a.py") == ["indent_size": "2", "end_of_line": "lf"])
        #expect(file.properties(forPath: "a.go") == ["indent_size": "4", "end_of_line": "lf"])
    }
}

struct EditorConfigSettingsTests {
    private func settings(_ properties: [String: String]) -> EditorConfigSettings {
        EditorConfigSettings(properties: properties)
    }

    @Test("Without settings the guess stays")
    func keepsGuess() {
        #expect(settings([:]).indentUnit(guessed: "\t") == "\t")
        #expect(settings([:]).indentUnit(guessed: "   ") == "   ")
    }

    @Test("indent_style and indent_size replace the guess")
    func replacesGuess() {
        #expect(settings(["indent_size": "2"]).indentUnit(guessed: "    ") == "  ")
        #expect(settings(["indent_style": "tab"]).indentUnit(guessed: "    ") == "\t")
        #expect(settings(["indent_style": "space", "indent_size": "3"]).indentUnit(guessed: "\t") == "   ")
        #expect(settings(["indent_style": "SPACE"]).indentUnit(guessed: "\t") == "    ")
        #expect(settings(["indent_style": "space"]).indentUnit(guessed: "  ") == "  ")
    }

    @Test("indent_size alone keeps a file of tabs in tabs")
    func sizeAloneKeepsTabs() {
        #expect(settings(["indent_size": "2"]).indentUnit(guessed: "\t") == "\t")
    }

    @Test("indent_size = tab takes tab_width")
    func sizeFromTabWidth() {
        let properties = ["indent_style": "space", "indent_size": "tab", "tab_width": "6"]
        #expect(settings(properties).indentUnit(guessed: "  ") == "      ")
        #expect(settings(["indent_style": "space", "indent_size": "tab"]).indentUnit(guessed: "  ") == "  ")
    }

    @Test("A size that is no size is left out")
    func badSize() {
        for size in ["0", "-1", "two", "1000000"] {
            #expect(settings(["indent_size": size]).indentSize == nil)
        }
    }

    @Test("unset and values the format does not know say nothing")
    func unset() {
        let parsed = settings([
            "indent_style": "unset", "indent_size": "unset", "end_of_line": "unset",
            "insert_final_newline": "maybe", "trim_trailing_whitespace": "unset", "charset": "unset",
        ])
        #expect(parsed == EditorConfigSettings())
    }

    @Test("Flags and line ends are read in any case")
    func values() {
        let parsed = settings([
            "end_of_line": "CRLF", "insert_final_newline": "True", "trim_trailing_whitespace": "FALSE",
        ])
        #expect(parsed.endOfLine == .crlf)
        #expect(parsed.insertsFinalNewline == true)
        #expect(parsed.trimsTrailingWhitespace == false)
    }

    @Test("Only a charset other than UTF-8 is called out")
    func charset() {
        #expect(!settings([:]).asksForOtherCharset)
        #expect(!settings(["charset": "UTF-8"]).asksForOtherCharset)
        #expect(!settings(["charset": "utf-8-bom"]).asksForOtherCharset)
        #expect(settings(["charset": "latin1"]).asksForOtherCharset)
    }
}
