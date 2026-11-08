import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct WorkspaceEditTests {
    /// What typescript-language-server 6.0.2 answers to renaming `b.ts` to `c.ts` while `a.ts` imports it.
    private static let typescriptAnswer = #"""
        {"changes":{"file:///project/a.ts":[{"range":{"start":{"line":0,"character":19},"end":{"line":0,"character":22}},"newText":"./c"}]}}
        """#

    private func parse(_ json: String) throws -> WorkspaceEdit {
        try #require(WorkspaceEdit(json: JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))))
    }

    private func edit(_ line: Int, _ start: Int, _ end: Int, _ text: String) -> LSPTextEdit {
        LSPTextEdit(
            range: LSPRange(
                start: LSPPosition(line: line, character: start),
                end: LSPPosition(line: line, character: end)
            ),
            newText: text
        )
    }

    @Test("The answer of typescript-language-server reads as one document with one edit")
    func typescriptServer() throws {
        let answer = try parse(Self.typescriptAnswer)
        #expect(
            answer.changes == [
                .text(uri: DocumentURI(rawValue: "file:///project/a.ts"), edits: [edit(0, 19, 22, "./c")])
            ]
        )
    }

    @Test("The answer of typescript-language-server changes the import it found")
    func typescriptServerApplied() throws {
        guard case .text(_, let edits) = try parse(Self.typescriptAnswer).changes.first else {
            Issue.record("expected a text change")
            return
        }
        let text = try TextEditApplication.apply(edits, to: "import { b } from \"./b\";\n", encoding: .utf16)
        #expect(text == "import { b } from \"./c\";\n")
    }

    @Test("Documents of `changes` go by URI, so the order does not depend on hashing")
    func changesOrder() throws {
        let answer = try parse(
            #"""
            {"changes":{
              "file:///b":[{"range":{"start":{"line":1,"character":0},"end":{"line":1,"character":1}},"newText":"b"}],
              "file:///a":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"newText":"a"}],
              "file:///none":[]
            }}
            """#
        )
        #expect(
            answer.changes == [
                .text(uri: DocumentURI(rawValue: "file:///a"), edits: [edit(0, 0, 1, "a")]),
                .text(uri: DocumentURI(rawValue: "file:///b"), edits: [edit(1, 0, 1, "b")]),
            ]
        )
    }

    @Test("`documentChanges` keep their order, wins over `changes`, and annotated edits read as plain ones")
    func documentChanges() throws {
        let answer = try parse(
            #"""
            {"changes":{"file:///ignored":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":0}},"newText":"x"}]},
             "documentChanges":[
              {"textDocument":{"uri":"file:///z","version":null},
               "edits":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"newText":"z","annotationId":"a"}]},
              {"kind":"rename","oldUri":"file:///old","newUri":"file:///new","options":{"overwrite":true,"ignoreIfExists":false}},
              {"textDocument":{"uri":"file:///new","version":3},
               "edits":[{"range":{"start":{"line":2,"character":0},"end":{"line":2,"character":1}},"newText":"n"}]},
              {"kind":"rename","oldUri":"file:///a","newUri":"file:///b"}
            ]}
            """#
        )
        #expect(
            answer.changes == [
                .text(uri: DocumentURI(rawValue: "file:///z"), edits: [edit(0, 0, 1, "z")]),
                .rename(
                    FileRename(
                        oldUri: DocumentURI(rawValue: "file:///old"),
                        newUri: DocumentURI(rawValue: "file:///new")
                    ),
                    overwrite: true,
                    ignoreIfExists: false
                ),
                .text(uri: DocumentURI(rawValue: "file:///new"), edits: [edit(2, 0, 1, "n")]),
                .rename(
                    FileRename(oldUri: DocumentURI(rawValue: "file:///a"), newUri: DocumentURI(rawValue: "file:///b")),
                    overwrite: false,
                    ignoreIfExists: false
                ),
            ]
        )
    }

    @Test("An empty `documentChanges` leaves `changes` in charge")
    func emptyDocumentChanges() throws {
        let answer = try parse(
            #"""
            {"documentChanges":[],
             "changes":{"file:///a":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"newText":"a"}]}}
            """#
        )
        #expect(answer.changes == [.text(uri: DocumentURI(rawValue: "file:///a"), edits: [edit(0, 0, 1, "a")])])
    }

    @Test("Steps the client did not declare stay in the list, in their place, so the caller can report them")
    func undeclaredSteps() throws {
        let answer = try parse(
            #"""
            {"documentChanges":[
              {"kind":"create","uri":"file:///new"},
              {"kind":"delete","uri":"file:///old"},
              {"kind":"rename","oldUri":"file:///only-old"},
              {"something":"else"}
            ]}
            """#
        )
        #expect(
            answer.changes == [
                .unsupported(kind: "create", uri: DocumentURI(rawValue: "file:///new")),
                .unsupported(kind: "delete", uri: DocumentURI(rawValue: "file:///old")),
                .unsupported(kind: "rename", uri: DocumentURI(rawValue: "file:///only-old")),
                .unsupported(kind: "edit", uri: nil),
            ]
        )
    }

    @Test("One edit that cannot be read makes its whole document unsupported, not half changed")
    func unreadableEdit() throws {
        let answer = try parse(
            #"""
            {"changes":{"file:///a":[
              {"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"newText":"a"},
              {"range":{"start":{"line":1,"character":0}},"newText":"b"}
            ],
            "file:///b":"nonsense"}}
            """#
        )
        #expect(
            answer.changes == [
                .unsupported(kind: "edit", uri: DocumentURI(rawValue: "file:///a")),
                .unsupported(kind: "edit", uri: DocumentURI(rawValue: "file:///b")),
            ]
        )
    }

    @Test("An object without changes is empty; anything but an object is no edit at all")
    func emptyAnswers() throws {
        #expect(try parse("{}").isEmpty)
        #expect(try parse(#"{"changes":{}}"#).isEmpty)
        #expect(WorkspaceEdit(json: .null) == nil)
        #expect(WorkspaceEdit(json: "nonsense") == nil)
    }

    @Test("A rename encodes the way the server reads it, with paths percent encoded")
    func renameEncoding() throws {
        let params = RenameFilesParams(files: [FileRename(oldPath: "/my project/a b.ts", newPath: "/my project/c.ts")])
        let json = try JSONValue(encoding: params)
        #expect(
            json == [
                "files": [
                    ["oldUri": "file:///my%20project/a%20b.ts", "newUri": "file:///my%20project/c.ts"]
                ]
            ]
        )
    }

    @Test("The client declares renames, without dynamic registration, and the rename resource operation")
    func clientCapabilities() {
        let workspace = InitializeParams.clientCapabilities["workspace"]
        #expect(
            workspace?["fileOperations"] == ["dynamicRegistration": false, "willRename": true, "didRename": true]
        )
        #expect(workspace?["workspaceEdit"] == ["documentChanges": true, "resourceOperations": ["rename"]])
    }

    @Test("A server's capabilities carry its rename filters; none declared means none")
    func serverCapabilities() throws {
        let capabilities = ServerCapabilities(
            json: try JSONDecoder().decode(
                JSONValue.self,
                from: Data(
                    #"""
                    {"workspace":{"fileOperations":{"willRename":{"filters":[
                      {"scheme":"file","pattern":{"glob":"**/*.{ts,js}","matches":"file"}},
                      {"scheme":"file","pattern":{"glob":"**","matches":"folder"}},
                      {"scheme":"file","pattern":{"matches":"file"}}
                    ]}}}}
                    """#.utf8
                )
            )
        )
        #expect(
            capabilities.willRenameFilters == [
                FileOperationFilter(scheme: "file", glob: "**/*.{ts,js}", kind: .file),
                FileOperationFilter(scheme: "file", glob: "**", kind: .folder),
            ]
        )
        #expect(capabilities.didRenameFilters.isEmpty)
        #expect(ServerCapabilities(json: [:]).willRenameFilters.isEmpty)
    }
}
