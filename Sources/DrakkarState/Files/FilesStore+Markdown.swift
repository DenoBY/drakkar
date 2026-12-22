import DrakkarCore
import DrakkarModel
import Foundation

/// How the editor shows a Markdown, SVG, CSV or TSV file: the source, the source beside its preview, or the
/// preview.
package enum MarkdownViewMode: String, Sendable, CaseIterable {
    case editor
    case split
    case preview

    /// The mode ⌥⌘P moves to: Editor → Split → Preview → Editor.
    package var next: MarkdownViewMode {
        switch self {
        case .editor: .split
        case .split: .preview
        case .preview: .editor
        }
    }
}

/// A file of a copy, which keeps its preview mode, and a table's delimiter and widths, even after its tab closes.
package struct MarkdownModeKey: Sendable, Hashable {
    package var copy: URL
    package var path: String
}

extension EditorDocument {
    /// True for `.md` and `.markdown` files, which can show a preview.
    package var isMarkdown: Bool { MarkdownFile.isMarkdown(path) }

    /// True for an SVG file: text with its picture beside it or in its place.
    package var isSVG: Bool { pictureKind == .svg }

    /// True for `.csv` and `.tsv` files, whose preview is a table.
    package var isTable: Bool { TableFile.isTable(path) }

    /// True for the files that switch between Editor, Split and Preview: Markdown, SVG, CSV and TSV.
    package var hasPreview: Bool { isMarkdown || isSVG || isTable }

    /// The file's key in the store's choices that outlive its tab.
    var modeKey: MarkdownModeKey { MarkdownModeKey(copy: copy, path: path) }
}

extension FilesStore {
    /// The mode a file shows in: Editor for a file without a preview; a Markdown file starts in
    /// Editor, an SVG, CSV or TSV in Preview, until switched.
    package func markdownMode(of document: EditorDocument) -> MarkdownViewMode {
        guard document.hasPreview else { return .editor }
        return markdownModes[document.modeKey] ?? (document.isSVG || document.isTable ? .preview : .editor)
    }

    /// Shows a Markdown, SVG, CSV or TSV file in `mode`; the choice lasts until Drakkar quits.
    package func setMarkdownMode(_ mode: MarkdownViewMode, for document: EditorDocument) {
        guard document.hasPreview else { return }
        markdownModes[document.modeKey] = mode
    }

    /// Takes what the viewer found in the picture it shows, for the status bar.
    ///
    /// - Parameters:
    ///   - facts: The size or the page; `nil` when the viewer shows no picture.
    ///   - document: The file shown.
    package func viewerShowed(_ facts: ViewerFacts?, in document: EditorDocument) {
        if document.facts.picture != facts { document.facts.picture = facts }
    }

    /// Moves a file with a preview to the next mode (⌥⌘P).
    package func cycleMarkdownMode(of document: EditorDocument) {
        setMarkdownMode(markdownMode(of: document).next, for: document)
    }

    /// Reads a file of a copy for a Markdown preview, such as an image it shows.
    ///
    /// Nothing outside the copy is read: not by `..`, not through a symlink.
    ///
    /// - Parameters:
    ///   - path: Path relative to the copy's root as a URL writes it, with percent escapes.
    ///   - copy: Root of the copy.
    /// - Returns: The bytes; `nil` when the file is outside the copy, missing or unreadable.
    package func previewResource(_ path: String, in copy: URL) async -> Data? {
        guard case .file(let relative, _) = MarkdownLinkTarget.resolve("/" + path, from: "") else { return nil }
        let file = copy.appending(path: relative, directoryHint: .notDirectory)
        let root = normalized(copy.path(percentEncoded: false))
        guard PathKey.isStrictlyInside(normalized(file.path(percentEncoded: false)), root) else { return nil }
        return try? await filesServices.files.read(file)
    }

    /// Opens the file a preview's link points at, in a tab of the same copy.
    ///
    /// A Markdown file opens in its own mode, or else in the mode of the file the link is in;
    /// any other file opens in Editor.
    ///
    /// - Parameters:
    ///   - path: The target relative to the copy's root.
    ///   - document: The file whose preview has the link.
    /// - Returns: False when the copy has no such file: nothing opens.
    @discardableResult
    package func openMarkdownLink(to path: String, from document: EditorDocument) -> Bool {
        if let listing = listings[document.copy], listing.isLoaded, !listing.files.contains(path) {
            return false
        }
        let key = MarkdownModeKey(copy: document.copy, path: path)
        if MarkdownFile.isMarkdown(path), markdownModes[key] == nil {
            markdownModes[key] = markdownMode(of: document)
        }
        open(path, in: document.copy)
        return true
    }

    /// Opens the file a file-line link names, at its line, in the first of `copies` that has it.
    ///
    /// - Parameters:
    ///   - reference: The path from a copy's root and the line, as ``MarkdownLinkOptions/fileLines`` links it.
    ///   - copies: Roots of the copies to look in, in order, such as a task's workspace and then the main
    ///     checkout; each one of this project.
    /// - Returns: False when none of them has the file: nothing opens.
    package func open(_ reference: FileReference, inFirstOf copies: [URL]) async -> Bool {
        for copy in copies {
            let file = copy.appending(path: reference.path, directoryHint: .notDirectory)
            guard (try? await filesServices.files.size(of: file)) != nil else { continue }
            // Re-check after await: the project may have closed meanwhile.
            guard project != nil else { return false }
            return open(url: file, at: reference.line.map { .line($0, column: 0, length: 0) })
        }
        return false
    }
}
