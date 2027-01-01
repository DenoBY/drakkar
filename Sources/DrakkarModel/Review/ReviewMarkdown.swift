#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Review notes as the markdown sent to the agent.
package enum ReviewMarkdown {
    /// First line of the markdown when the caller gives none.
    package static let defaultTitle = "# Review comments"

    /// The line under the title: the notes are sent at once, and without it the agent takes a question such as
    /// "Why not a constant?" for a change to make.
    package static let instruction =
        "Answer the questions and change no code for them; change code only where a comment asks for a change."

    /// The title of notes on a commit: the commit, then where their line numbers come from, as the agent edits
    /// the working copy.
    ///
    /// ```
    /// # Review comments on commit a41c9e2 (feat(daemon): ring buffer per session)
    /// Line numbers are of the files in a41c9e2 (`git show a41c9e2:<path>`); the files may have changed since.
    /// ```
    ///
    /// - Parameters:
    ///   - hash: The commit's short hash.
    ///   - subject: The first line of its message.
    ///   - repository: Its repository when the agent's folder holds several; `nil` for the folder's own.
    /// - Returns: The two lines, to pass as `title` to ``render(_:title:)``.
    package static func commitTitle(hash: String, subject: String, in repository: Repository? = nil) -> String {
        "# Review comments on commit \(hash)\(of(repository)) (\(subject))\n"
            + "Line numbers are of the files in \(hash) (\(show(hash, in: repository))); "
            + "the files may have changed since."
    }

    package static func branchTitle(
        _ name: String,
        isCommit: Bool = false,
        folderBranch: String?,
        in repository: Repository? = nil
    ) -> String {
        let kind = isCommit ? "commit" : "branch"
        let folder = repository.map { "\($0.prefix) of this folder" } ?? "this folder"
        let place = "The code is in that \(kind), not in \(folder)" + (folderBranch.map { ", which is on \($0)" } ?? "")
        return "# Review comments on \(kind) \(name)\(of(repository))\n"
            + (folderBranch == name ? "" : place + ". ")
            + "Line numbers are of the files in \(name) (\(show(name, in: repository)))."
    }

    package struct Repository: Sendable, Hashable {
        package var prefix: String
        package var folder: String

        package init(prefix: String, folder: String) {
            self.prefix = prefix
            self.folder = folder
        }
    }

    private static func of(_ repository: Repository?) -> String {
        repository.map { " of \($0.prefix.dropLast())" } ?? ""
    }

    private static func show(_ revision: String, in repository: Repository?) -> String {
        guard let repository else { return "`git show \(revision):<path>`" }
        return "`git -C \(ShellQuote.word(repository.folder)) show \(revision):<path>`, "
            + "the path without \(repository.prefix)"
    }

    /// Renders notes grouped by file, files and lines sorted.
    ///
    /// ```
    /// # Review comments
    /// Answer the questions and change no code for them; change code only where a comment asks for a change.
    ///
    /// ## Sources/App.swift
    /// - **L42** `let x = 1`
    ///   Why not a constant?
    /// ```
    ///
    /// A note on a range starts `- **L47-49**` and quotes its rows in a fenced block before the text; a
    /// note on a removed line starts `- **L42 (removed, old file)**`.
    ///
    /// - Parameters:
    ///   - notes: Notes to render; the order does not matter.
    ///   - title: First line, which tells what was reviewed.
    /// - Returns: The markdown, or `nil` when there are no notes.
    package static func render(_ notes: [ReviewNote], title: String = defaultTitle) -> String? {
        render(notes.map { LineNote(note: $0, onRemovedLine: $0.isOnRemovedLine) }, title: title)
    }

    /// Renders notes with the rows they show under; an outdated note goes by the line it shows
    /// under now and says its code changed, quoting the code it was written on.
    ///
    /// ```
    /// - **L54 (line changed; the note was on)** `let x = 1`
    /// - **L50 (lines changed; the note was on L47-49)**
    /// ```
    ///
    /// - Parameters:
    ///   - notes: Notes to render; the order does not matter.
    ///   - title: First line, which tells what was reviewed.
    /// - Returns: The markdown, or `nil` when there are no notes.
    package static func render(_ notes: [LineNote], title: String = defaultTitle) -> String? {
        guard !notes.isEmpty else { return nil }
        let byPath = Dictionary(grouping: notes, by: \.note.path)
        // Byte order of UTF-8 is code point order: the same on every machine, whatever the locale.
        let paths = byPath.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var lines = [title, instruction, ""]
        for path in paths {
            lines.append("## \(path)")
            // Notes on the same line keep the order they were written in.
            let sorted = (byPath[path] ?? []).enumerated().sorted {
                (line(of: $0.element), $0.offset) < (line(of: $1.element), $1.offset)
            }
            for shown in sorted.map(\.element) {
                let note = shown.note
                let code = note.code.trimming(.whitespacesAndNewlines)
                if let endLine = note.endLine {
                    let range = DiffExcerpt.label(note.line...max(note.line, endLine))
                    let label =
                        shown.isOutdated
                        ? "\(row(of: shown)) (\(shown.changeWording); the note was on \(range))" : range
                    lines.append("- **\(label)**")
                    lines += indented(note.block ?? "")
                } else {
                    // A removed line is numbered in the old file, which the agent no longer has open.
                    // Without code there is nothing the note was on to quote: the caption ends at the change.
                    let outdated =
                        code.isEmpty ? shown.changeWording : "\(shown.changeWording); the note was on"
                    let label =
                        shown.isOutdated
                        ? "\(row(of: shown)) (\(outdated))"
                        : note.isOnRemovedLine ? "L\(note.line) (removed, old file)" : "L\(note.line)"
                    lines.append(code.isEmpty ? "- **\(label)**" : "- **\(label)** \(inlineCode(code))")
                }
                lines += indented(note.text)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// The line a note is listed by: where it shows when outdated, else where it is.
    private static func line(of note: LineNote) -> Int {
        note.isOutdated ? note.rowLine : note.note.line
    }

    /// `L54` for the row an outdated note shows under, `L54, old file` for a removed row.
    private static func row(of note: LineNote) -> String {
        note.onRemovedLine ? "L\(note.rowLine), old file" : "L\(note.rowLine)"
    }

    /// The lines of `text` as the body of a list item; empty lines stay empty.
    private static func indented(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n").map { $0.isEmpty ? "" : "  \($0)" }
    }

    /// `code` in backticks; a fence longer than any run of backticks inside keeps it intact.
    private static func inlineCode(_ code: String) -> String {
        var longest = 0
        var run = 0
        for character in code {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        guard longest > 0 else { return "`\(code)`" }
        let fence = String(repeating: "`", count: longest + 1)
        return "\(fence) \(code) \(fence)"
    }
}
