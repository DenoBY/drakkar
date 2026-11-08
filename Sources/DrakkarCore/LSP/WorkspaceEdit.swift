import DrakkarModel
import Foundation

/// A file or folder moving from one URI to another, as `workspace/willRenameFiles` and
/// `workspace/didRenameFiles` name it.
package struct FileRename: Sendable, Hashable, Codable {
    package var oldUri: DocumentURI
    package var newUri: DocumentURI

    package init(oldUri: DocumentURI, newUri: DocumentURI) {
        self.oldUri = oldUri
        self.newUri = newUri
    }

    /// Makes the rename of an absolute path without touching the file system.
    package init(oldPath: String, newPath: String) {
        self.init(oldUri: DocumentURI(path: oldPath), newUri: DocumentURI(path: newPath))
    }
}

/// Parameters of `workspace/willRenameFiles` and `workspace/didRenameFiles`.
package struct RenameFilesParams: Sendable, Hashable, Codable {
    package var files: [FileRename]

    package init(files: [FileRename]) {
        self.files = files
    }
}

/// What a server wants changed across the project, in the order it must happen.
package struct WorkspaceEdit: Sendable, Hashable {
    /// One step of an edit.
    package enum Change: Sendable, Hashable {
        /// Text replacements in one document, never an empty list.
        case text(uri: DocumentURI, edits: [LSPTextEdit])
        /// A file moved on disk; later steps address it by its new URI.
        case rename(FileRename, overwrite: Bool, ignoreIfExists: Bool)
        /// A step Drakkar does not apply: a `create` or `delete` the client never declared, or one
        /// it cannot read. Kept so the caller reports it instead of half applying a document.
        case unsupported(kind: String, uri: DocumentURI?)
    }

    package var changes: [Change]

    package init(changes: [Change] = []) {
        self.changes = changes
    }

    /// Reads the object a server answers with, `changes` or `documentChanges`, whichever it filled.
    ///
    /// `documentChanges` wins, as the specification asks of a client that declares it; its order is
    /// the order of the steps. `changes` has no order of its own, so its documents go by URI.
    /// - Returns: `nil` for anything but an object.
    package init?(json: JSONValue) {
        guard json.objectValue != nil else { return nil }
        if let steps = json["documentChanges"]?.arrayValue, !steps.isEmpty {
            changes = steps.compactMap(Self.change(fromStep:))
        } else {
            changes = (json["changes"]?.objectValue ?? [:])
                .sorted { $0.key < $1.key }
                .compactMap { Self.textChange(uri: DocumentURI(rawValue: $0.key), edits: $0.value) }
        }
    }

    /// Whether there is nothing to do.
    package var isEmpty: Bool { changes.isEmpty }

    private static func change(fromStep step: JSONValue) -> Change? {
        guard let kind = step["kind"]?.stringValue else {
            guard let uri = step["textDocument"]?["uri"]?.stringValue else {
                return .unsupported(kind: "edit", uri: nil)
            }
            return textChange(uri: DocumentURI(rawValue: uri), edits: step["edits"] ?? .null)
        }
        guard kind == "rename", let old = step["oldUri"]?.stringValue, let new = step["newUri"]?.stringValue else {
            let uri = (step["uri"] ?? step["oldUri"])?.stringValue
            return .unsupported(kind: kind, uri: uri.map { DocumentURI(rawValue: $0) })
        }
        return .rename(
            FileRename(oldUri: DocumentURI(rawValue: old), newUri: DocumentURI(rawValue: new)),
            overwrite: step["options"]?["overwrite"]?.boolValue ?? false,
            ignoreIfExists: step["options"]?["ignoreIfExists"]?.boolValue ?? false
        )
    }

    /// A document's replacements; one the client cannot read makes the whole document unsupported,
    /// since the rest of them alone would leave it half changed.
    private static func textChange(uri: DocumentURI, edits: JSONValue) -> Change? {
        guard let list = edits.arrayValue else { return .unsupported(kind: "edit", uri: uri) }
        guard !list.isEmpty else { return nil }
        let read = list.compactMap { try? $0.decode(LSPTextEdit.self) }
        return read.count == list.count ? .text(uri: uri, edits: read) : .unsupported(kind: "edit", uri: uri)
    }
}
