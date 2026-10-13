import DrakkarCore
import Testing

struct SnippetTests {
    private func stops(_ snippet: Snippet) -> [String] {
        snippet.stops.map { "\($0.index):\($0.range.lowerBound)..<\($0.range.upperBound)" }
    }

    @Test("Numbered tab stops become empty places, $0 last")
    func plainStops() {
        let snippet = Snippet(parsing: "print($1)$0")
        #expect(snippet.text == "print()")
        #expect(stops(snippet) == ["1:6..<6", "0:7..<7"])
    }

    @Test("Placeholders insert their default and select it")
    func placeholders() {
        let snippet = Snippet(parsing: "open(${1:path}, ${2:mode})")
        #expect(snippet.text == "open(path, mode)")
        #expect(stops(snippet) == ["1:5..<9", "2:11..<15"])
    }

    @Test("Nested placeholders keep both ranges")
    func nested() {
        let snippet = Snippet(parsing: "${1:foo(${2:x})}")
        #expect(snippet.text == "foo(x)")
        #expect(stops(snippet) == ["1:0..<6", "2:4..<5"])
    }

    @Test("A choice inserts its first option")
    func choice() {
        let snippet = Snippet(parsing: "${1|public,private|} func")
        #expect(snippet.text == "public func")
        #expect(stops(snippet) == ["1:0..<6"])
    }

    @Test("Escapes produce literal characters")
    func escapes() {
        #expect(Snippet(parsing: #"cost \$5 \} \\"#).text == #"cost $5 } \"#)
    }

    @Test("Unknown variables stay as typed, known ones expand")
    func variables() {
        #expect(Snippet(parsing: "$this->name").text == "$this->name")
        #expect(Snippet(parsing: "${TM_FILENAME:file}").text == "file")
        #expect(Snippet(parsing: "$TM_FILENAME", variables: ["TM_FILENAME": "a.py"]).text == "a.py")
        #expect(Snippet(parsing: "${TM_FILENAME/(.*)/$1/}").text.isEmpty)
    }

    @Test("A repeated tab stop keeps only its first place")
    func mirrors() {
        let snippet = Snippet(parsing: "${1:x} = ${1:x}")
        #expect(snippet.text == "x = x")
        #expect(stops(snippet) == ["1:0..<1"])
    }

    @Test("A broken snippet is inserted as text without tab stops")
    func broken() {
        let snippet = Snippet(parsing: #"${1:unclosed \$"#)
        #expect(snippet.text == "${1:unclosed $")
        #expect(snippet.stops.isEmpty)
    }

    @Test("Tab-stop offsets are UTF-16 units")
    func utf16Offsets() {
        let snippet = Snippet(parsing: "👋(${1:x})")
        #expect(stops(snippet) == ["1:3..<4"])
    }
}
