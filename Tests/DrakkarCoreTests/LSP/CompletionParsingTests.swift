import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct CompletionParsingTests {
    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test("itemDefaults supply data and the edit range")
    func itemDefaults() throws {
        let result = try json(
            #"""
            {"isIncomplete": true,
             "itemDefaults": {"editRange": {"start": {"line": 2, "character": 4}, "end": {"line": 2, "character": 6}},
                              "data": {"id": 7}, "insertTextFormat": 2},
             "items": [{"label": "print", "insertText": "print($1)"}]}
            """#
        )
        let list = CompletionList(result: result)
        #expect(list.isIncomplete)
        let item = try #require(list.items.first)
        #expect(item.isSnippet)
        #expect(item.newText == "print($1)")
        #expect(item.textEdit?.insert.start == LSPPosition(line: 2, character: 4))
        #expect(item.raw["data"] == ["id": 7])
    }

    @Test("Insert and replace ranges are kept apart")
    func insertReplace() throws {
        let result = try json(
            #"""
            [{"label": "getName", "kind": 2,
              "textEdit": {"newText": "getName",
                           "insert": {"start": {"line": 0, "character": 2}, "end": {"line": 0, "character": 5}},
                           "replace": {"start": {"line": 0, "character": 2}, "end": {"line": 0, "character": 9}}}}]
            """#
        )
        let item = try #require(CompletionList(result: result).items.first)
        #expect(item.kind == .method)
        #expect(item.textEdit?.insert.end.character == 5)
        #expect(item.textEdit?.replace.end.character == 9)
    }

    @Test("Items with multi-line edit ranges or no label are dropped")
    func invalidItems() throws {
        let result = try json(
            #"""
            [{"label": "bad", "textEdit": {"newText": "x",
               "range": {"start": {"line": 0, "character": 0}, "end": {"line": 1, "character": 0}}}},
             {"label": ""},
             {"label": "good"}]
            """#
        )
        #expect(CompletionList(result: result).items.map(\.label) == ["good"])
    }

    @Test("Label details, deprecation tags and markdown documentation are read")
    func details() throws {
        let result = try json(
            #"""
            [{"label": "open", "labelDetails": {"detail": "(path)", "description": "os"}, "tags": [1],
              "documentation": {"kind": "markdown", "value": "**Opens**"}, "detail": "def open"}]
            """#
        )
        let item = try #require(CompletionList(result: result).items.first)
        #expect(item.labelDetail == "(path)")
        #expect(item.description == "os")
        #expect(item.isDeprecated)
        #expect(item.documentation == LSPMarkup(kind: .markdown, value: "**Opens**"))
    }

    @Test("A resolved item keeps unknown fields and gains auto-import edits")
    func resolveMerge() throws {
        let item = try #require(CompletionItem(json: ["label": "Path", "data": ["k": 1]]))
        let resolved = item.merging(
            resolved: try json(
                #"""
                {"label": "Path", "documentation": "A path",
                 "additionalTextEdits": [{"range": {"start": {"line": 0, "character": 0},
                                                    "end": {"line": 0, "character": 0}},
                                          "newText": "from pathlib import Path\n"}]}
                """#
            )
        )
        #expect(resolved.isResolved)
        #expect(resolved.raw["data"] == ["k": 1])
        #expect(resolved.additionalTextEdits.count == 1)
        #expect(resolved.documentation?.value == "A path")
    }

    @Test("The row's detail is the resolved detail on one line, else the description")
    func rowDetail() throws {
        let item = try #require(CompletionItem(json: ["label": "Path", "labelDetails": ["description": "pathlib"]]))
        #expect(item.rowDetail == "pathlib")
        let resolved = item.merging(resolved: ["detail": "Auto import from 'pathlib'\nclass Path\r\n\n(object)"])
        #expect(resolved.rowDetail == "Auto import from 'pathlib' class Path (object)")
        let indented = item.merging(resolved: ["detail": "def open(\n    path: str,\n) -> File"])
        #expect(indented.rowDetail == "def open( path: str, ) -> File")
    }

    @Test("A null result is an empty list")
    func nullResult() {
        #expect(CompletionList(result: .null).items.isEmpty)
    }

    @Test("Diagnostics decode and unknown tags are skipped")
    func diagnostics() throws {
        let params = try json(
            #"""
            {"uri": "file:///tmp/a.py", "version": 3, "diagnostics": [
              {"range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 4}},
               "severity": 1, "code": "reportUndefinedVariable", "source": "Pyright",
               "message": "\"foo\" is not defined", "tags": [1, 99]}]}
            """#
        ).decode(PublishDiagnosticsParams.self)
        let diagnostic = try #require(params.diagnostics.first)
        #expect(params.uri.path == "/tmp/a.py")
        #expect(diagnostic.severity == .error)
        #expect(diagnostic.tags == [.unnecessary])
        #expect(diagnostic.code == "reportUndefinedVariable")
    }

    @Test("Definition results accept Location, a list and LocationLink")
    func definitions() throws {
        let single = try json(
            #"{"uri": "file:///a.py", "range": {"start": {"line": 3, "character": 4}, "end": {"line": 3, "character": 8}}}"#
        )
        #expect(DefinitionResult.locations(from: single).first?.range.start.line == 3)
        let links = try json(
            #"""
            [{"targetUri": "file:///b.py",
              "targetRange": {"start": {"line": 1, "character": 0}, "end": {"line": 9, "character": 0}},
              "targetSelectionRange": {"start": {"line": 2, "character": 4}, "end": {"line": 2, "character": 9}}}]
            """#
        )
        let link = try #require(DefinitionResult.locations(from: links).first)
        #expect(link.uri.path == "/b.py")
        #expect(link.range.start == LSPPosition(line: 2, character: 4))
        #expect(DefinitionResult.locations(from: .null).isEmpty)
    }

    @Test("Server capabilities read sync kind, triggers and position encoding")
    func capabilities() throws {
        let capabilities = ServerCapabilities(
            json: try json(
                #"""
                {"positionEncoding": "utf-8", "textDocumentSync": {"openClose": true, "change": 2, "save": {}},
                 "completionProvider": {"triggerCharacters": [".", ""], "resolveProvider": true},
                 "signatureHelpProvider": {"triggerCharacters": ["("], "retriggerCharacters": [","]},
                 "definitionProvider": true, "workspaceSymbolProvider": {}}
                """#
            )
        )
        #expect(capabilities.positionEncoding == .utf8)
        #expect(capabilities.textDocumentSync == .incremental)
        #expect(capabilities.wantsSave)
        #expect(capabilities.completionTriggerCharacters == ["."])
        #expect(capabilities.completionResolve)
        #expect(capabilities.signatureRetriggerCharacters == [","])
        #expect(capabilities.hasDefinition && capabilities.hasWorkspaceSymbol)
    }
}
