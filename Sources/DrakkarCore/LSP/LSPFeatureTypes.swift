import DrakkarModel
import Foundation

// MARK: - Diagnostics

/// A problem the server found in a document.
package struct LSPDiagnostic: Sendable, Hashable, Codable {
    /// How serious the problem is; servers may leave it out.
    package enum Severity: Int, Sendable, Hashable, Codable {
        case error = 1
        case warning = 2
        case information = 3
        case hint = 4
    }

    /// Extra rendering hints: faded unused code, struck-through deprecated symbols.
    package enum Tag: Int, Sendable, Hashable, Codable {
        case unnecessary = 1
        case deprecated = 2
    }

    package var range: LSPRange
    package var severity: Severity?
    /// The server's code for the problem, a number or a string.
    package var code: JSONValue?
    package var source: String?
    package var message: String
    package var tags: [Tag]?

    package init(range: LSPRange, severity: Severity?, message: String) {
        self.range = range
        self.severity = severity
        self.message = message
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        range = try container.decode(LSPRange.self, forKey: .range)
        severity = try? container.decodeIfPresent(Severity.self, forKey: .severity)
        code = try? container.decodeIfPresent(JSONValue.self, forKey: .code)
        source = try? container.decodeIfPresent(String.self, forKey: .source)
        message = try container.decode(String.self, forKey: .message)
        // Unknown tag values from newer servers must not drop the whole diagnostic.
        let rawTags = (try? container.decodeIfPresent([Int].self, forKey: .tags)) ?? nil
        tags = rawTags?.compactMap(Tag.init(rawValue:))
    }
}

/// Parameters of `textDocument/publishDiagnostics`: the full current set for one document.
package struct PublishDiagnosticsParams: Sendable, Hashable, Codable {
    package var uri: DocumentURI
    package var version: Int?
    package var diagnostics: [LSPDiagnostic]

    package init(uri: DocumentURI, version: Int?, diagnostics: [LSPDiagnostic]) {
        self.uri = uri
        self.version = version
        self.diagnostics = diagnostics
    }

    /// Whether the diagnostics are for a version older than `sent`, the last one the server got.
    ///
    /// The server publishes again for the newer text. Diagnostics without a version are taken as
    /// being for the latest text: many servers leave it out.
    package func isStale(sent: Int) -> Bool {
        guard let version else { return false }
        return version < sent
    }
}

// MARK: - Definition

/// Parses a `textDocument/definition` result: one `Location`, a list of them, `LocationLink`s or `null`.
///
/// `LocationLink` is read as its target selection range, falling back to the whole target range.
package enum DefinitionResult {
    /// Returns the locations in the result, skipping entries without a URI or range.
    package static func locations(from result: JSONValue) -> [LSPLocation] {
        let entries: [JSONValue] =
            switch result {
            case .array(let items): items
            case .object: [result]
            default: []
            }
        return entries.compactMap { entry in
            let uri = entry["uri"] ?? entry["targetUri"]
            let range = entry["range"] ?? entry["targetSelectionRange"] ?? entry["targetRange"]
            guard let uri = uri?.stringValue, let range, let decoded = try? range.decode(LSPRange.self) else {
                return nil
            }
            return LSPLocation(uri: DocumentURI(rawValue: uri), range: decoded)
        }
    }
}

// MARK: - Completion

/// Why completion was asked for.
package enum CompletionTriggerKind: Int, Sendable, Hashable, Codable {
    /// Typed identifier characters or an explicit shortcut.
    case invoked = 1
    /// One of the server's trigger characters was typed.
    case triggerCharacter = 2
    /// The previous answer was incomplete and the word grew.
    case incomplete = 3
}

/// Parameters of `textDocument/completion`.
package struct CompletionParams: Sendable, Hashable, Codable {
    /// Why completion was asked for and which character triggered it.
    package struct Context: Sendable, Hashable, Codable {
        package var triggerKind: CompletionTriggerKind
        package var triggerCharacter: String?
    }

    package var textDocument: TextDocumentIdentifier
    package var position: LSPPosition
    package var context: Context

    package init(uri: DocumentURI, position: LSPPosition, trigger: CompletionTriggerKind, character: String? = nil) {
        textDocument = TextDocumentIdentifier(uri: uri)
        self.position = position
        context = Context(triggerKind: trigger, triggerCharacter: character)
    }
}

/// The kind of a completion item, shown as an icon or tag in the list.
package enum CompletionItemKind: Int, Sendable, Hashable, Codable {
    case text = 1, method, function, constructor, field, variable, `class`, interface, module, property
    case unit, value, `enum`, keyword, snippet, color, file, reference, folder, enumMember
    case constant, `struct`, event, `operator`, typeParameter
}

/// The edit a completion item makes on the caret line: insert and replace variants share a line.
package struct CompletionTextEdit: Sendable, Hashable {
    /// Range replaced when inserting; ends at the caret where the server asked.
    package var insert: LSPRange
    /// Range replaced when overwriting the rest of the word after the caret.
    package var replace: LSPRange
    package var newText: String
}

/// One completion item from the server.
///
/// The original JSON is kept in `raw`: `completionItem/resolve` must get the item back with
/// fields the client does not model (`data`), and a resolved item is merged over it.
package struct CompletionItem: Sendable, Hashable, Codable {
    package private(set) var raw: JSONValue
    package private(set) var label = ""
    /// Text right after the label, usually a signature (`labelDetails.detail`).
    package private(set) var labelDetail = ""
    /// Secondary text at the end of the row: `labelDetails.description`, or `detail`.
    package private(set) var description = ""
    package private(set) var detail = ""
    package private(set) var documentation: LSPMarkup?
    package private(set) var kind: CompletionItemKind?
    package private(set) var isDeprecated = false
    package private(set) var isPreselected = false
    package private(set) var sortText = ""
    package private(set) var filterText = ""
    /// Text to insert, before snippet expansion.
    package private(set) var newText = ""
    package private(set) var isSnippet = false
    /// The server formatted indentation itself (`insertTextMode: asIs`); the editor must not re-indent.
    package private(set) var keepsIndentation = false
    package private(set) var textEdit: CompletionTextEdit?
    /// Edits elsewhere in the file, usually an import line.
    package private(set) var additionalTextEdits: [LSPTextEdit] = []
    package private(set) var command: LSPCommand?
    /// Whether `completionItem/resolve` already filled the item.
    package private(set) var isResolved = false
    /// Whether the item is a word from the open file rather than a server answer.
    package private(set) var isBufferWord = false

    /// Reads an item; `nil` when it has no label or its edit ranges are unusable.
    package init?(json: JSONValue) {
        raw = json
        fill()
        guard isValid else { return nil }
    }

    /// Makes an item for a word of the open file, used while no server answers.
    package init(word: String) {
        raw = ["label": .string(word)]
        fill()
        isBufferWord = true
    }

    package init(from decoder: any Decoder) throws {
        let json = try JSONValue(from: decoder)
        guard let item = CompletionItem(json: json) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unusable completion item")
            )
        }
        self = item
    }

    package func encode(to encoder: any Encoder) throws {
        try raw.encode(to: encoder)
    }

    /// The text at the end of the list's row, on one line: a resolved `detail` can run over several.
    package var rowDetail: String {
        (detail.isEmpty ? description : detail)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
    }

    /// Returns the item with the fields of a `completionItem/resolve` answer laid over it.
    package func merging(resolved: JSONValue) -> CompletionItem {
        var copy = self
        if case .object(let fields) = resolved, case .object(var base) = raw {
            base.merge(fields) { _, new in new }
            copy.raw = .object(base)
            copy.fill()
            if !copy.isValid {
                copy = self
            }
        }
        copy.isResolved = true
        return copy
    }

    private var isValid: Bool {
        guard !label.isEmpty else { return false }
        guard raw["textEdit"] != nil else { return true }
        // The spec requires single-line ranges on one line; anything else has no sane insertion point.
        return textEdit != nil
    }

    private mutating func fill() {
        let details = raw["labelDetails"]
        label = raw["label"]?.stringValue ?? ""
        labelDetail = details?["detail"]?.stringValue ?? ""
        detail = raw["detail"]?.stringValue ?? ""
        let detailsDescription = details?["description"]?.stringValue ?? ""
        description = detailsDescription.isEmpty ? detail : detailsDescription
        documentation = raw["documentation"].flatMap { try? $0.decode(LSPMarkup.self) }
        kind = raw["kind"]?.intValue.flatMap(CompletionItemKind.init(rawValue:))
        let tags = raw["tags"]?.arrayValue ?? []
        isDeprecated = raw["deprecated"]?.boolValue == true || tags.contains(1)
        isPreselected = raw["preselect"]?.boolValue == true
        sortText = nonEmpty(raw["sortText"]) ?? label
        filterText = nonEmpty(raw["filterText"]) ?? label
        isSnippet = raw["insertTextFormat"]?.intValue == 2
        keepsIndentation = raw["insertTextMode"]?.intValue == 1
        textEdit = nil
        if let edit = raw["textEdit"] {
            let insert = Self.singleLine(edit["insert"] ?? edit["range"])
            let replace = Self.singleLine(edit["replace"] ?? edit["range"])
            newText = edit["newText"]?.stringValue ?? ""
            if let insert, let replace, insert.start.line == replace.start.line {
                textEdit = CompletionTextEdit(insert: insert, replace: replace, newText: newText)
            }
        } else {
            newText = nonEmpty(raw["insertText"]) ?? label
        }
        additionalTextEdits = (raw["additionalTextEdits"]?.arrayValue ?? []).compactMap {
            try? $0.decode(LSPTextEdit.self)
        }
        command = raw["command"].flatMap { try? $0.decode(LSPCommand.self) }
    }

    private func nonEmpty(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    private static func singleLine(_ value: JSONValue?) -> LSPRange? {
        guard var range = value.flatMap({ try? $0.decode(LSPRange.self) }), range.isSingleLine else { return nil }
        range.end.character = max(range.start.character, range.end.character)
        return range
    }
}

/// A parsed `textDocument/completion` answer.
package struct CompletionList: Sendable, Hashable {
    package var items: [CompletionItem]
    /// The server did not send everything; typing further must ask again.
    package var isIncomplete: Bool

    package init(items: [CompletionItem], isIncomplete: Bool) {
        self.items = items
        self.isIncomplete = isIncomplete
    }

    /// Parses a completion result: an item array, a `CompletionList` or `null`.
    ///
    /// `itemDefaults` are merged into each item first: pyright puts `data` there, and resolve
    /// cannot find the item without it.
    package init(result: JSONValue) {
        let rawItems: [JSONValue]
        var defaults: [String: JSONValue] = [:]
        switch result {
        case .array(let items):
            rawItems = items
            isIncomplete = false
        case .object:
            rawItems = result["items"]?.arrayValue ?? []
            isIncomplete = result["isIncomplete"]?.boolValue ?? false
            defaults = result["itemDefaults"]?.objectValue ?? [:]
        default:
            rawItems = []
            isIncomplete = false
        }
        items = rawItems.compactMap { CompletionItem(json: Self.applying(defaults, to: $0)) }
    }

    private static func applying(_ defaults: [String: JSONValue], to item: JSONValue) -> JSONValue {
        guard !defaults.isEmpty, case .object(var merged) = item else { return item }
        for key in ["commitCharacters", "insertTextFormat", "insertTextMode", "data"] where merged[key] == nil {
            merged[key] = defaults[key]
        }
        if let range = defaults["editRange"], merged["textEdit"] == nil {
            let text = merged["textEditText"] ?? merged["insertText"] ?? merged["label"] ?? ""
            if range["start"] != nil {
                merged["textEdit"] = ["range": range, "newText": text]
            } else {
                merged["textEdit"] = [
                    "insert": range["insert"] ?? .null, "replace": range["replace"] ?? .null, "newText": text,
                ]
            }
        }
        return .object(merged)
    }
}

// MARK: - Signature help

/// Parameters of `textDocument/signatureHelp`.
package struct SignatureHelpParams: Sendable, Hashable, Codable {
    /// Why signature help was asked for, and whether a hint is already showing.
    package struct Context: Sendable, Hashable, Codable {
        package var triggerKind: CompletionTriggerKind
        package var triggerCharacter: String?
        package var isRetrigger: Bool
    }

    package var textDocument: TextDocumentIdentifier
    package var position: LSPPosition
    package var context: Context

    package init(
        uri: DocumentURI,
        position: LSPPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) {
        textDocument = TextDocumentIdentifier(uri: uri)
        self.position = position
        context = Context(triggerKind: trigger, triggerCharacter: character, isRetrigger: isRetrigger)
    }
}

/// The signature line to show above the caret and the parameter being typed in it.
package struct SignatureHint: Sendable, Hashable {
    package var label: String
    /// UTF-16 range of the active parameter inside `label`.
    package var activeParameter: Range<Int>?

    package init(label: String, activeParameter: Range<Int>?) {
        self.label = label
        self.activeParameter = activeParameter
    }

    /// Reads a `textDocument/signatureHelp` result; `nil` when there is nothing to show.
    package init?(result: JSONValue) {
        let signatures = (result["signatures"]?.arrayValue ?? []).filter { $0.objectValue != nil }
        guard !signatures.isEmpty else { return nil }
        let index = result["activeSignature"]?.intValue ?? 0
        let signature = signatures.indices.contains(index) ? signatures[index] : signatures[0]
        guard let label = signature["label"]?.stringValue, !label.isEmpty else { return nil }
        self.label = label
        // The signature's own activeParameter (3.16) wins: pyright sends both and the global one is off by one.
        let active = signature["activeParameter"]?.intValue ?? result["activeParameter"]?.intValue
        let parameters = (signature["parameters"]?.arrayValue ?? []).filter { $0.objectValue != nil }
        guard let active, parameters.indices.contains(active) else {
            activeParameter = nil
            return
        }
        activeParameter = Self.span(of: active, in: parameters, label: label)
    }

    private static func span(of active: Int, in parameters: [JSONValue], label: String) -> Range<Int>? {
        let units = label.utf16.count
        if let offsets = parameters[active]["label"]?.arrayValue, offsets.count == 2,
            let start = offsets[0].intValue, let end = offsets[1].intValue
        {
            let lower = min(max(0, start), units)
            return lower..<min(max(lower, end), units)
        }
        // A string label can repeat (a parameter named like the function), so each parameter is
        // searched after the previous one, starting inside the parentheses.
        let text = label as NSString
        let open = text.range(of: "(")
        var position = open.location == NSNotFound ? 0 : open.location + 1
        for index in 0...active {
            guard let name = parameters[index]["label"]?.stringValue, !name.isEmpty else { return nil }
            let found = text.range(of: name, range: NSRange(location: position, length: units - position))
            guard found.location != NSNotFound else { return nil }
            if index == active {
                return found.location..<(found.location + found.length)
            }
            position = found.location + found.length
        }
        return nil
    }
}
