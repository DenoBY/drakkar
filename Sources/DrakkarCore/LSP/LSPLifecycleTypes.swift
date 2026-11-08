import DrakkarModel
import Foundation

/// A workspace folder sent in `initialize`.
package struct WorkspaceFolder: Sendable, Hashable, Codable {
    package var uri: DocumentURI
    package var name: String

    package init(uri: DocumentURI, name: String) {
        self.uri = uri
        self.name = name
    }
}

/// Parameters of the `initialize` request.
package struct InitializeParams: Sendable, Hashable, Codable {
    /// The client's name, shown in server logs.
    package struct ClientInfo: Sendable, Hashable, Codable {
        package var name: String
        package var version: String?
    }

    /// Client process id; servers exit when it dies, so a crashed app leaves no servers behind.
    package var processId: Int?
    package var clientInfo: ClientInfo
    package var rootUri: DocumentURI
    package var rootPath: String
    package var workspaceFolders: [WorkspaceFolder]
    package var initializationOptions: JSONValue?
    package var capabilities: JSONValue

    /// Makes the parameters for a project root with the capabilities Drakkar's editor supports.
    package init(processId: Int?, root: String, initializationOptions: JSONValue?) {
        self.processId = processId
        clientInfo = ClientInfo(name: "Drakkar")
        rootUri = DocumentURI(path: root)
        rootPath = root
        let name = (root as NSString).lastPathComponent
        workspaceFolders = [WorkspaceFolder(uri: rootUri, name: name.isEmpty ? "repo" : name)]
        self.initializationOptions = initializationOptions
        capabilities = Self.clientCapabilities
    }

    /// What the editor can do with server answers.
    package static let clientCapabilities: JSONValue = [
        "general": ["positionEncodings": ["utf-16"]],
        "window": ["workDoneProgress": true],
        "workspace": [
            "configuration": true,
            "workspaceFolders": true,
            "symbol": ["symbolKind": [:]],
            // Registrations are acknowledged and dropped, so only what `initialize` declares counts.
            "fileOperations": ["dynamicRegistration": false, "willRename": true, "didRename": true],
            "workspaceEdit": ["documentChanges": true, "resourceOperations": ["rename"]],
        ],
        "textDocument": [
            "synchronization": ["didSave": true],
            // Location is simpler to handle; LocationLink is still parsed because some servers send it anyway.
            "definition": ["linkSupport": false],
            "implementation": ["linkSupport": false],
            "references": [:],
            // The tree tells which type holds a member.
            "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
            "publishDiagnostics": ["relatedInformation": false, "tagSupport": ["valueSet": [1, 2]]],
            "completion": [
                "contextSupport": true,
                "insertTextMode": 2,
                "completionItem": [
                    "snippetSupport": true,
                    // typescript sends ". , ; (" as commit characters, and a dot typed after a name
                    // would silently accept somebody else's item.
                    "commitCharactersSupport": false,
                    "insertReplaceSupport": true,
                    "labelDetailsSupport": true,
                    "deprecatedSupport": true,
                    "tagSupport": ["valueSet": [1]],
                    "preselectSupport": true,
                    "documentationFormat": ["markdown", "plaintext"],
                    // typescript sends auto-import edits only in resolve.
                    "resolveSupport": ["properties": ["documentation", "detail", "additionalTextEdits"]],
                    "insertTextModeSupport": ["valueSet": [1, 2]],
                ],
                "completionList": [
                    "itemDefaults": ["commitCharacters", "editRange", "insertTextFormat", "insertTextMode", "data"]
                ],
            ],
            // The standard names; the editor colours the tokens it has a role for, tree-sitter the rest.
            "semanticTokens": [
                "requests": ["full": true],
                "tokenTypes": [
                    "namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter",
                    "variable", "property", "enumMember", "event", "function", "method", "macro", "keyword",
                    "modifier", "comment", "string", "number", "regexp", "operator", "decorator",
                ],
                "tokenModifiers": [
                    "declaration", "definition", "readonly", "static", "deprecated", "abstract", "async",
                    "modification", "documentation", "defaultLibrary",
                ],
                "formats": ["relative"],
                "overlappingTokenSupport": false,
                "multilineTokenSupport": false,
                "augmentsSyntaxTokens": true,
            ],
            "signatureHelp": [
                "contextSupport": true,
                "signatureInformation": [
                    "documentationFormat": ["markdown", "plaintext"],
                    "parameterInformation": ["labelOffsetSupport": true],
                    "activeParameterSupport": true,
                ],
            ],
        ],
    ]
}

/// How the server wants document changes sent.
package enum TextDocumentSyncKind: Int, Sendable, Hashable, Codable {
    case none = 0
    case full = 1
    case incremental = 2
}

/// The parts of the server's capabilities the client acts on.
package struct ServerCapabilities: Sendable, Hashable, Decodable {
    package var positionEncoding: PositionEncoding = .utf16
    package var textDocumentSync: TextDocumentSyncKind = .full
    /// Whether the server wants `didSave` notifications.
    package var wantsSave = false
    /// Whether `didSave` must carry the saved text.
    package var saveIncludesText = false
    package var hasCompletion = false
    package var completionTriggerCharacters: [String] = []
    package var completionResolve = false
    package var hasSignatureHelp = false
    package var signatureTriggerCharacters: [String] = []
    package var signatureRetriggerCharacters: [String] = []
    package var hasDefinition = false
    package var hasWorkspaceSymbol = false
    package var hasReferences = false
    package var hasDocumentSymbol = false
    /// Whether the server finds what implements a declaration, or what it implements.
    package var hasImplementation = false
    /// Names of the semantic token types and modifiers, when the server colours whole documents.
    package var semanticTokensLegend: SemanticTokensLegend?
    /// What the server wants to be asked about before a rename, by the old path.
    package var willRenameFilters: [FileOperationFilter] = []
    /// What the server wants to be told about after a rename, by the old path.
    package var didRenameFilters: [FileOperationFilter] = []

    package init() {}

    package init(from decoder: any Decoder) throws {
        self.init(json: try JSONValue(from: decoder))
    }

    /// Reads the capabilities object of an `initialize` result, ignoring fields it does not know.
    package init(json: JSONValue) {
        if let encoding = json["positionEncoding"]?.stringValue.flatMap(PositionEncoding.init(rawValue:)) {
            positionEncoding = encoding
        }
        let sync = json["textDocumentSync"]
        if let kind = (sync?.intValue ?? sync?["change"]?.intValue).flatMap(TextDocumentSyncKind.init(rawValue:)) {
            textDocumentSync = kind
        }
        if let save = sync?["save"] {
            wantsSave = save.boolValue ?? (save.objectValue != nil)
            saveIncludesText = save["includeText"]?.boolValue ?? false
        }
        if let completion = json["completionProvider"], completion.objectValue != nil {
            hasCompletion = true
            completionTriggerCharacters = Self.characters(completion["triggerCharacters"])
            completionResolve = completion["resolveProvider"]?.boolValue ?? false
        }
        if let signature = json["signatureHelpProvider"], signature.objectValue != nil {
            hasSignatureHelp = true
            signatureTriggerCharacters = Self.characters(signature["triggerCharacters"])
            signatureRetriggerCharacters = Self.characters(signature["retriggerCharacters"])
        }
        hasDefinition = Self.isProvided(json["definitionProvider"])
        hasWorkspaceSymbol = Self.isProvided(json["workspaceSymbolProvider"])
        hasReferences = Self.isProvided(json["referencesProvider"])
        hasDocumentSymbol = Self.isProvided(json["documentSymbolProvider"])
        hasImplementation = Self.isProvided(json["implementationProvider"])
        if let provider = json["semanticTokensProvider"], Self.isProvided(provider["full"]),
            let legend = provider["legend"]
        {
            semanticTokensLegend = SemanticTokensLegend(
                tokenTypes: (legend["tokenTypes"]?.arrayValue ?? []).compactMap(\.stringValue),
                tokenModifiers: (legend["tokenModifiers"]?.arrayValue ?? []).compactMap(\.stringValue)
            )
        }
        let fileOperations = json["workspace"]?["fileOperations"]
        willRenameFilters = Self.filters(fileOperations?["willRename"])
        didRenameFilters = Self.filters(fileOperations?["didRename"])
    }

    private static func filters(_ registration: JSONValue?) -> [FileOperationFilter] {
        (registration?["filters"]?.arrayValue ?? []).compactMap(FileOperationFilter.init(json:))
    }

    private static func characters(_ value: JSONValue?) -> [String] {
        (value?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
    }

    private static func isProvided(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        return value.boolValue ?? (value.objectValue != nil)
    }
}

/// Parameters of `textDocument/didOpen`.
package struct DidOpenTextDocumentParams: Sendable, Hashable, Codable {
    /// The opened document with its full text.
    package struct Item: Sendable, Hashable, Codable {
        package var uri: DocumentURI
        package var languageId: String
        package var version: Int
        package var text: String
    }

    package var textDocument: Item

    package init(uri: DocumentURI, languageId: String, version: Int, text: String) {
        textDocument = Item(uri: uri, languageId: languageId, version: version, text: text)
    }
}

/// A document reference with the version the change produces.
package struct VersionedTextDocumentIdentifier: Sendable, Hashable, Codable {
    package var uri: DocumentURI
    package var version: Int
}

/// A document reference.
package struct TextDocumentIdentifier: Sendable, Hashable, Codable {
    package var uri: DocumentURI

    package init(uri: DocumentURI) {
        self.uri = uri
    }
}

/// Parameters of `textDocument/semanticTokens/full`.
package struct SemanticTokensParams: Sendable, Hashable, Codable {
    package var textDocument: TextDocumentIdentifier

    package init(uri: DocumentURI) {
        textDocument = TextDocumentIdentifier(uri: uri)
    }
}

/// The colours a server gave a document, with the text they colour.
package struct SemanticTokensResult: Sendable, Hashable {
    /// Spans with a role, in UTF-16 offsets of `text`.
    package var tokens: [SyntaxToken]
    /// The document as the server had it when it answered.
    package var text: String

    package init(tokens: [SyntaxToken], text: String) {
        self.tokens = tokens
        self.text = text
    }
}

/// One change in `didChange`: a replaced range, or the whole text when `range` is `nil`.
package struct TextDocumentContentChange: Sendable, Hashable, Codable {
    package var range: LSPRange?
    package var text: String

    package init(range: LSPRange?, text: String) {
        self.range = range
        self.text = text
    }
}

/// Parameters of `textDocument/didChange`.
package struct DidChangeTextDocumentParams: Sendable, Hashable, Codable {
    package var textDocument: VersionedTextDocumentIdentifier
    package var contentChanges: [TextDocumentContentChange]

    package init(uri: DocumentURI, version: Int, changes: [TextDocumentContentChange]) {
        textDocument = VersionedTextDocumentIdentifier(uri: uri, version: version)
        contentChanges = changes
    }
}

/// Parameters of `textDocument/didSave`.
package struct DidSaveTextDocumentParams: Sendable, Hashable, Codable {
    package var textDocument: TextDocumentIdentifier
    /// The saved text, sent only when the server asked for it.
    package var text: String?

    package init(uri: DocumentURI, text: String?) {
        textDocument = TextDocumentIdentifier(uri: uri)
        self.text = text
    }
}

/// Parameters of `textDocument/didClose`.
package struct TextDocumentParams: Sendable, Hashable, Codable {
    package var textDocument: TextDocumentIdentifier

    package init(uri: DocumentURI) {
        textDocument = TextDocumentIdentifier(uri: uri)
    }
}

/// Parameters of position requests: definition, completion, signature help.
package struct TextDocumentPositionParams: Sendable, Hashable, Codable {
    package var textDocument: TextDocumentIdentifier
    package var position: LSPPosition

    package init(uri: DocumentURI, position: LSPPosition) {
        textDocument = TextDocumentIdentifier(uri: uri)
        self.position = position
    }
}

/// Parameters of `workspace/symbol`.
package struct WorkspaceSymbolParams: Sendable, Hashable, Codable {
    package var query: String

    package init(query: String) {
        self.query = query
    }
}

/// Parameters of `textDocument/references`.
package struct ReferenceParams: Sendable, Hashable, Codable {
    package struct Context: Sendable, Hashable, Codable {
        package var includeDeclaration: Bool
    }

    package var textDocument: TextDocumentIdentifier
    package var position: LSPPosition
    package var context: Context

    /// Asks for the uses of the symbol at `position`, its declaration left out.
    package init(uri: DocumentURI, position: LSPPosition) {
        textDocument = TextDocumentIdentifier(uri: uri)
        self.position = position
        context = Context(includeDeclaration: false)
    }
}

/// A `$/progress` notification: work done progress of indexing and similar tasks.
package struct ProgressParams: Sendable, Hashable, Codable {
    /// The phase of the work: started, progressing, finished.
    package enum Kind: String, Sendable, Codable {
        case begin, report, end
    }

    /// The work-done progress payload; servers fill only some fields.
    package struct Value: Sendable, Hashable, Codable {
        package var kind: Kind?
        package var title: String?
        package var message: String?
        package var percentage: Double?
    }

    package var token: JSONValue
    package var value: Value
}
