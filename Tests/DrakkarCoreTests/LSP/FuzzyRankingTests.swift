import DrakkarCore
import Testing

struct FuzzyMatcherTests {
    @Test("Exact, prefix, camel-hump and fuzzy matches get their tiers")
    func tiers() {
        #expect(FuzzyMatcher.match("User", "User")?.tier == .exact)
        #expect(FuzzyMatcher.match("use", "User")?.tier == .prefix)
        #expect(FuzzyMatcher.match("gFN", "getFileName")?.tier == .camelHump)
        #expect(FuzzyMatcher.match("fina", "getFileName")?.tier == .camelHump)
        #expect(FuzzyMatcher.match("gtfn", "getFileName")?.tier == .fuzzy)
    }

    @Test("The first letter must start a word of the candidate")
    func wordStartOnly() {
        #expect(FuzzyMatcher.match("ab", "grab") == nil)
        #expect(FuzzyMatcher.match("ab", "aBc") != nil)
        #expect(FuzzyMatcher.match("name", "file_name")?.tier == .camelHump)
    }

    @Test("Characters missing from the candidate do not match")
    func noMatch() {
        #expect(FuzzyMatcher.match("xyz", "getFileName") == nil)
        #expect(FuzzyMatcher.match("names", "name") == nil)
    }

    @Test("Matched positions point at the candidate characters")
    func positions() {
        #expect(FuzzyMatcher.match("gfn", "getFileName")?.positions == [0, 3, 7])
        #expect(FuzzyMatcher.match("", "anything")?.positions == [])
    }

    @Test("Positions are UTF-16 offsets after non-ASCII characters")
    func utf16Positions() {
        #expect(FuzzyMatcher.match("nb", "👋_name_b")?.positions == [3, 8])
    }

    @Test("A word-start match scores above a match inside a word")
    func scores() throws {
        let boundary = try #require(FuzzyMatcher.match("fn", "file_name"))
        let inner = try #require(FuzzyMatcher.match("fn", "fontname"))
        #expect(boundary.score > inner.score)
    }
}

struct CompletionRankerTests {
    private func items(_ labels: [String]) -> [CompletionItem] {
        labels.compactMap { CompletionItem(json: ["label": .string($0)]) }
    }

    private func labels(_ ranked: [RankedCompletion]) -> [String] {
        ranked.map(\.item.label)
    }

    @Test("Exact beats prefix beats camel hump beats fuzzy")
    func tierOrder() {
        let ranked = CompletionRanker().rank(items(["gadget", "goodEnoughThing", "getFileName", "get"]), query: "get")
        #expect(labels(ranked) == ["get", "getFileName", "goodEnoughThing", "gadget"])
    }

    @Test("A capitalised query ranks the class above the keyword")
    func firstLetterCase() {
        let ranked = CompletionRanker().rank(items(["use_soap_error_handler", "User"]), query: "Use")
        #expect(labels(ranked) == ["User", "use_soap_error_handler"])
    }

    @Test("Names already in scope rank above auto-imports")
    func autoImportLast() throws {
        let local = try #require(CompletionItem(json: ["label": "Path", "sortText": "b"]))
        let imported = try #require(
            CompletionItem(json: [
                "label": "PathLike", "sortText": "a",
                "additionalTextEdits": [
                    [
                        "range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 0]],
                        "newText": "import os\n",
                    ]
                ],
            ])
        )
        let ranked = CompletionRanker().rank([imported, local], query: "Pa")
        #expect(labels(ranked) == ["Path", "PathLike"])
    }

    @Test("Recent picks and file words rank higher")
    func locality() {
        var ranker = CompletionRanker(fileWords: ["request_body"])
        let list = items(["request_args", "request_body", "request_cookies"])
        #expect(labels(ranker.rank(list, query: "req")).first == "request_body")
        ranker.recordPick("request_cookies")
        #expect(labels(ranker.rank(list, query: "req")).first == "request_cookies")
    }

    @Test("Without a query the preselected item comes first, then sortText")
    func emptyQuery() throws {
        let preselected = try #require(CompletionItem(json: ["label": "zeta", "preselect": true]))
        let ranked = CompletionRanker().rank([preselected] + items(["beta", "alpha"]), query: "")
        #expect(labels(ranked) == ["zeta", "alpha", "beta"])
    }

    @Test("Non-matching items are filtered out and the list is capped")
    func filterAndLimit() {
        let ranked = CompletionRanker(limit: 2).rank(items(["alpha", "alps", "alto", "beta"]), query: "al")
        #expect(ranked.count == 2)
        #expect(!labels(ranked).contains("beta"))
    }

    @Test("Buffer words come closest to the caret first")
    func bufferWords() {
        let lines = ["far_away = 1", "", "near_word = far_away", "x = 2", "caret here"]
        let words = BufferWords.collect(lines: lines, caretLine: 4)
        #expect(Array(words.prefix(3)) == ["caret", "here", "far_away"])
        #expect(words.contains("far_away"))
        #expect(!words.contains("x"))
        #expect(BufferWords.wordStart(in: "  $this->na", caret: 11) == 9)
        #expect(BufferWords.wordStart(in: "foo($var", caret: 8) == 4)
    }
}
