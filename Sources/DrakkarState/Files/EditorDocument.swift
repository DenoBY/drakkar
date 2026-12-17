import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// One file open in a file tab: a path in one copy of the project.
///
/// The editor view owns the text being typed and reports it with ``FilesStore/edited(_:text:)``;
/// the document keeps the version on disk, so it can tell unsaved edits from the agent's.
@Observable
package final class EditorDocument: Identifiable {
    /// What the tab can show.
    package enum Content: Sendable, Hashable {
        case loading
        case text
        /// An image or a PDF the viewer shows from ``picture``.
        case picture
        /// A file the viewer of its kind shows, never edited: a workbook from ``picture``; a video played from
        /// ``url`` on this Mac and from ``picture`` on a server; a video macOS does not play, of which it shows only
        /// that.
        case viewer(ViewerKind)
        /// The file is binary, not UTF-8, too large or unreadable; the words say which.
        case unreadable(String)

        /// True for a file a viewer shows from its bytes or its URL, not the editor: a picture, a workbook, a video.
        package var isViewed: Bool {
            switch self {
            case .picture, .viewer: true
            case .loading, .text, .unreadable: false
            }
        }
    }

    /// Whether the text on screen is on disk.
    package enum SaveState: Sendable, Hashable {
        case saved
        /// Edited; saved by itself after a pause in typing, or with ⌘S.
        case unsaved
        /// A write has run longer than ``FilesStore/savingIndicatorDelay``: a slow or network disk.
        case saving
        /// Writing failed; the message is the file system's reason in plain words.
        case failed(String)
        /// The file is on a server that does not answer: the edit waits here and is saved once it answers.
        case offline

        /// True for a state that stays in sight while typing goes on, until a write works: a failure, the server
        /// away.
        var staysWhileTyping: Bool {
            switch self {
            case .failed, .offline: true
            case .saved, .unsaved, .saving: false
            }
        }
    }

    package let id = UUID()
    /// Root of the copy the file belongs to.
    package let copy: URL
    /// Path relative to the copy's root.
    package internal(set) var path: String
    package internal(set) var content: Content = .loading
    package internal(set) var format = TextFormat()
    package internal(set) var language: SyntaxLanguage?
    package internal(set) var isDirty = false
    package internal(set) var saveState: SaveState = .saved
    /// The file changed on disk while it had unsaved edits.
    package internal(set) var conflict: ExternalChange?
    /// Merge… on the version on disk, while it is open.
    package internal(set) var diskMerge: DiskMerge?
    /// Zero-based lines that open a conflict region (`<<<<<<<`) while the file is one a stopped merge or
    /// rebase could not merge; empty otherwise.
    package internal(set) var conflictStarts: [Int] = []
    /// Text the editor must load in place of what it shows: a reload or a resolved conflict.
    package internal(set) var replacement: TextReplacement?
    /// A place to select and scroll to, such as a search hit or a definition.
    package internal(set) var reveal: TextReveal?
    /// Lines changed against the base the copy is compared with.
    package internal(set) var changes: FileChangeSummary?
    package internal(set) var diagnostics: [EditorDiagnostic] = []
    /// Colours from the language server's semantic tokens, in UTF-16 offsets of the text the editor shows.
    ///
    /// The editor lays them over tree-sitter's. Empty without a server that colours documents.
    package internal(set) var semanticTokens: [SyntaxToken] = []
    /// Members nothing in the project uses, found by asking the language server; drawn as unused
    /// code with the server's own diagnostics.
    package internal(set) var unusedMembers: [EditorDiagnostic] = []
    package internal(set) var languageStatus: LanguageStatus = .none
    /// The caret, zero-based, for the status bar.
    package internal(set) var caret = BufferPosition(line: 0, column: 0)
    /// Length of the selection in UTF-16 units; 0 for a caret.
    package internal(set) var selectionLength = 0
    /// Where the selection ends, zero-based; the caret for a caret.
    @ObservationIgnored var selectionEnd = BufferPosition(line: 0, column: 0)
    /// The bytes the viewer shows: an image or a PDF while ``content`` is ``Content/picture``; a workbook, or a video
    /// on a server, while it is ``Content/viewer(_:)``. `nil` for a video on this Mac: the player reads ``url`` itself.
    package internal(set) var picture: PictureBytes?
    /// Grows every time a video is read new or changed on disk, on this Mac or on a server: the player loads it again.
    package internal(set) var videoVersion = 0
    /// Size of the file on disk when it was last read, for the status bar; `nil` when it is not there.
    package internal(set) var fileSize: Int?
    /// True when the file reads as binary, not as text in another encoding or too large: the status
    /// bar calls one without an extension `Binary`.
    package internal(set) var isBinary = false
    /// What the viewer found in the picture it shows, for the status bar; `nil` when it shows none.
    package internal(set) var viewerFacts: ViewerFacts?
    /// What the table of a CSV or TSV file shows, for the status bar; `nil` until the table is read.
    package internal(set) var tableFacts: TableFacts?
    /// What the table of a workbook shows, for the status bar; `nil` until the viewer read it.
    package internal(set) var spreadsheetFacts: SpreadsheetFacts?
    /// What the player found in the video, for the status bar; `nil` until it loaded it.
    package internal(set) var videoFacts: VideoFacts?
    /// The malformed row of the table the next click on the status bar's warning goes to, counting from the first.
    package internal(set) var nextMalformed = 0

    /// The text the editor shows, as it last reported it.
    @ObservationIgnored package internal(set) var buffer = ""
    /// The text last read from or written to disk: the common base of both sides of a conflict.
    @ObservationIgnored var savedText = ""
    /// The file did not open because its server did not answer: it is read again once the server does.
    @ObservationIgnored var waitsForMachine = false
    /// The bytes on disk when the file was last read or written; a write goes through only
    /// while the disk still holds them.
    @ObservationIgnored var savedSnapshot: DiskSnapshot = .missing
    /// The size and date of a file the viewer shows without reading its bytes, when it was last measured; `nil` while
    /// it is not on disk.
    @ObservationIgnored var measured: MeasuredFile?
    /// What `.editorconfig` last said about the file; read again with every save.
    @ObservationIgnored var editorConfig = EditorConfigSettings()
    /// The text came from Undo or Redo, so a save writes it as it is until the next typed edit: cleaning it would
    /// take back what ⌘Z just restored and clear Redo, and ⌘Z could never get past a cleanup.
    @ObservationIgnored var savesAsIs = false
    /// The pending automatic save.
    @ObservationIgnored var saveTask: Task<Void, Never>?
    /// The save or disk check running now; the next one waits for it, so they never overlap.
    @ObservationIgnored var operation: Task<Void, Never>?
    @ObservationIgnored var replacementCount = 0
    /// Reads of the picture so far; numbers ``PictureBytes/version``.
    @ObservationIgnored var pictureReads = 0
    @ObservationIgnored var revealCount = 0
    /// The language server serving the file, once it started.
    @ObservationIgnored var server: DocumentServer?
    /// Starts of the file's server in flight; a request meanwhile starts no second one.
    @ObservationIgnored var serverStarts = 0
    /// The pending `didChange`, sent after a short pause in typing.
    @ObservationIgnored var syncTask: Task<Void, Never>?
    /// Requests for ``semanticTokens``; only the newest answer counts.
    @ObservationIgnored var semanticTokenReads = LatestWins()
    /// The zero-based lines the editor shows; declarations on them are asked about first, and none
    /// before the editor shows the file.
    @ObservationIgnored var visibleLines: ClosedRange<Int>?
    /// The pending or running look for unused members, after a pause in typing or scrolling.
    @ObservationIgnored var usageTask: Task<Void, Never>?
    /// Looks for unused members; only the newest one's end counts.
    @ObservationIgnored var usageLooks = LatestWins()
    /// True while a look asks the server: it takes up lines scrolled to meanwhile by itself.
    @ObservationIgnored var isLookingForUnusedMembers = false
    /// The last answer for each declaration, by ``MemberDeclaration/key``: whether the project uses it.
    ///
    /// An edit or a save keeps it, so the marks hold until a new answer replaces them.
    @ObservationIgnored var usage: [String: Bool] = [:]
    /// The declarations answered since the last edit of the file or save of any file of the project.
    @ObservationIgnored var freshUsage: Set<String> = []
    /// Words edits of the file wrote or took away since the last look that finished: declarations
    /// off screen of these names are asked again, others keep their answers until shown.
    @ObservationIgnored var editedWords: Set<String> = []
    /// True when every declaration off screen is asked again: the server is new or read the project again.
    @ObservationIgnored var rechecksAllUsage = false
    /// What ``changes`` compares the buffer with; `nil` outside git or when git could not say.
    @ObservationIgnored var changeBase: ChangeBase?
    @ObservationIgnored var changeBaseReads = LatestWins()
    /// The commits a refresh of the tree last read ``changeBase`` at.
    @ObservationIgnored var changeBaseCommits: ChangeBaseCommits?
    @ObservationIgnored var changeRuns = LatestWins()
    /// The pending diff of the buffer, coalescing a burst of keystrokes.
    @ObservationIgnored var changesTask: Task<Void, Never>?

    init(copy: URL, path: String) {
        self.copy = copy
        self.path = path
        language = SyntaxLanguage.forPath(path)
    }

    /// The file on disk.
    package var url: URL {
        copy.appending(path: path, directoryHint: .notDirectory)
    }

    /// The file name, shown on the tab.
    package var name: String {
        (path as NSString).lastPathComponent
    }

    /// How the viewer shows the file, by its extension; `nil` for a file shown only as text.
    package var pictureKind: PictureKind? {
        PictureKind.of(path)
    }

    /// How the viewer shows a workbook or a video, by its extension; `nil` for any other file.
    package var viewerKind: ViewerKind? {
        ViewerKind.of(path)
    }

    /// True for a file read as bytes and only viewed, by its name: an image, a PDF, a workbook, a video.
    package var isViewOnly: Bool {
        readsAs != .text
    }

    /// How the file's name has it read and shown.
    var readsAs: ReadKind {
        if let kind = viewerKind { return .viewer(kind) }
        return pictureKind?.isViewOnly == true ? .picture : .text
    }

    /// The folder part with its trailing `/`, empty at the root.
    package var folder: String {
        String(path.dropLast(name.count))
    }

    /// Forgets the replacement once the editor loaded it.
    package func replacementLoaded(_ replacement: TextReplacement) {
        if self.replacement == replacement { self.replacement = nil }
    }

    /// Forgets the reveal once the editor scrolled to it.
    package func revealDone(_ reveal: TextReveal) {
        if self.reveal == reveal { self.reveal = nil }
    }

    /// Puts `text` in the editor; only the user's own Take and Apply and a save's cleanup are `undoable`.
    func replace(with text: String, undoable: Bool = false) {
        replacementCount += 1
        moveSemanticTokens(to: text)
        moveUnusedMembers(to: text)
        buffer = text
        savesAsIs = false
        replacement = TextReplacement(id: replacementCount, text: text, isUndoable: undoable)
    }

    /// Puts the text a save cleaned up in the editor, keeping the caret and the undo history.
    ///
    /// A replacement the editor has not loaded yet is about another text: the cleaned one goes in its place, whole.
    func replace(with cleanup: TextCleanup) {
        let pending = replacement
        replace(with: cleanup.text, undoable: pending?.isUndoable ?? true)
        if pending == nil { replacement?.cleanup = cleanup }
    }

    /// Moves the semantic colours with a change of the text, until the server colours the new one.
    func moveSemanticTokens(to text: String) {
        guard !semanticTokens.isEmpty else { return }
        let moved = SemanticTokens.moved(semanticTokens, from: buffer, to: text)
        if moved != semanticTokens { semanticTokens = moved }
    }

    /// Moves the unused members' marks with a change of the text, until the next look.
    ///
    /// The marks the change cut into go. The answers stay until asked again: the change may have
    /// added or removed a use.
    func moveUnusedMembers(to text: String) {
        outdateUsage()
        if !usage.isEmpty { editedWords.formUnion(FileLanguageServers.words(changedFrom: buffer, to: text)) }
        guard !unusedMembers.isEmpty else { return }
        let moved = FileLanguageServers.diagnostics(unusedMembers, from: buffer, to: text)
        if moved != unusedMembers { unusedMembers = moved }
    }

    /// Takes every answer for one about an older text or project; they mark the declarations until
    /// asked again. `everywhere` asks about the ones off screen again too, not only those shown.
    func outdateUsage(everywhere: Bool = false) {
        freshUsage = []
        if everywhere { rechecksAllUsage = true }
    }

    func show(_ place: TextReveal.Place) {
        revealCount += 1
        reveal = TextReveal(id: revealCount, place: place)
    }

    /// Forgets what the viewers found in the file, as it is gone or read again as another kind.
    func forgetViewerFacts() {
        viewerFacts = nil
        spreadsheetFacts = nil
        videoFacts = nil
    }
}

/// How a file is read and shown, by its name: a rename that changes it reads the file again.
enum ReadKind: Hashable {
    /// Text in the editor, an SVG too.
    case text
    /// An image or a PDF, read as bytes.
    case picture
    case viewer(ViewerKind)
}

/// A file as measured without reading it.
struct MeasuredFile: Equatable {
    var size: Int
    var date: Date?
}

/// The bytes of an image or a PDF as last read from disk.
package struct PictureBytes: Sendable {
    package var data: Data
    /// Grows with every read, so the viewer decodes the bytes only once per read.
    package var version: Int

    package init(data: Data, version: Int) {
        self.data = data
        self.version = version
    }
}

/// What the table of a CSV or TSV file shows, for the status bar.
package struct TableFacts: Sendable, Hashable {
    /// Rows under the header.
    package var rows: Int
    package var columns: Int
    /// Rows the filter leaves; `nil` while nothing is typed in it.
    package var shownRows: Int?
    /// The malformed rows, one-based as the table numbers them, in file order.
    package var malformedRows: [Int]
    /// The file line each malformed row starts on.
    package var malformedLines: [Int]
    /// The delimiter the table was read with.
    package var delimiter: CSVDelimiter
    /// True when the delimiter was found in the text, false when it was picked in the status bar.
    package var isDetected: Bool

    package init(
        rows: Int,
        columns: Int,
        shownRows: Int? = nil,
        malformedRows: [Int] = [],
        malformedLines: [Int] = [],
        delimiter: CSVDelimiter,
        isDetected: Bool
    ) {
        self.rows = rows
        self.columns = columns
        self.shownRows = shownRows
        self.malformedRows = malformedRows
        self.malformedLines = malformedLines
        self.delimiter = delimiter
        self.isDetected = isDetected
    }
}

/// What the table of a workbook shows, for the status bar.
package struct SpreadsheetFacts: Sendable, Hashable {
    /// Rows of the sheet shown under its header row.
    package var rows: Int
    package var columns: Int
    /// Rows the filter leaves; `nil` while nothing is typed in it.
    package var shownRows: Int?

    package init(rows: Int, columns: Int, shownRows: Int? = nil) {
        self.rows = rows
        self.columns = columns
        self.shownRows = shownRows
    }
}

/// What the player found in a video, for the status bar.
package struct VideoFacts: Sendable, Hashable {
    /// The picture as shown, turned as the video asks, in pixels.
    package var width: Int
    package var height: Int
    package var duration: Duration

    package init(width: Int, height: Int, duration: Duration) {
        self.width = width
        self.height = height
        self.duration = duration
    }
}

/// What the viewer found in the picture it shows, for the status bar.
package enum ViewerFacts: Sendable, Hashable {
    /// An image in pixels, or an SVG in its own units.
    case size(width: Int, height: Int)
    /// A PDF: the page at the middle of the view, one-based, and the number of pages.
    case page(Int, of: Int)
}

/// Text the editor loads in place of its own.
package struct TextReplacement: Sendable, Hashable {
    package var id: Int
    package var text: String
    /// True for the user's Take and Apply and a save's cleanup, one undo step; a reload from disk is none, as undoing it
    /// would put the old text back and autosave would write it over the agent's edit.
    package var isUndoable = false
    /// The edits to apply when only a save's cleanup changed the text, keeping the caret and the undo history.
    ///
    /// A text on screen other than their base, as after a key pressed since, skips them: the store has that text,
    /// and the next save cleans it.
    package var cleanup: TextCleanup?
}

/// A place the editor selects and scrolls to.
package struct TextReveal: Sendable, Hashable {
    /// Where to go.
    package enum Place: Sendable, Hashable {
        /// One-based line, UTF-16 column and length of the selection.
        case line(Int, column: Int, length: Int)
        /// A range of the whole text.
        case range(NSRange)
    }

    package var id: Int
    package var place: Place
}

/// What happened on disk to a file the editor shows, when it cannot simply reload.
package struct ExternalChange: Sendable, Hashable {
    /// What is on disk now.
    package enum Kind: Sendable, Hashable {
        /// Other text; the editor's edits wait for a choice.
        case changed(String)
        /// The file was deleted or moved away.
        case deleted
        /// The file is there but no longer text the editor can show (binary, too large, unreadable).
        case unreadable(String)
    }

    package var kind: Kind
    /// The bytes on disk, for a write that must not overwrite anything newer.
    package var snapshot: DiskSnapshot
    package var date: Date
    /// The agent working in the copy, `nil` when nothing runs there.
    package var agent: AgentKind?

    package init(kind: Kind, snapshot: DiskSnapshot, date: Date, agent: AgentKind?) {
        self.kind = kind
        self.snapshot = snapshot
        self.date = date
        self.agent = agent
    }

    /// The text on disk, when there is text.
    package var text: String? {
        if case .changed(let text) = kind { return text }
        return nil
    }

    /// False when the file on disk was only measured, too large to read: Keep mine could never
    /// write over it, as nothing can tell whether it changed again.
    package var canKeepMine: Bool {
        if case .tooLarge = snapshot { return false }
        return true
    }
}

/// Merge… open on a file changed on disk under unsaved edits: the versions it compares, as they were when it opened.
package struct DiskMerge: Sendable, Hashable {
    /// The text last read or written: what your edits and the change on disk both grew from.
    package var base: String
    /// Your text in the tab.
    package var mine: String
    /// The text on disk.
    package var theirs: String
    /// The bytes on disk when Merge… opened; Apply writes only over them, so a newer write is never lost.
    package var snapshot: DiskSnapshot
    /// The agent working in the copy, `nil` when nothing runs there.
    package var agent: AgentKind?
    /// When the file changed on disk.
    package var date: Date
}

/// How much of a file the copy changed, for the gutter and the editor's Open in Review.
package nonisolated struct FileChangeSummary: Sendable, Hashable {
    package var additions: Int
    package var deletions: Int
    /// What it is compared with: `vs main`, `uncommitted`, `not in git`.
    package var against: String
    /// Changed lines of the buffer.
    package var lines: [LineChange]

    /// True for a file git does not know yet: every line is new.
    package var isNew: Bool {
        against == Self.notInGit
    }

    static let notInGit = "not in git"
}

/// A run of lines the copy added or changed, one-based in the buffer.
package nonisolated struct LineChange: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case added
        case changed
        /// Lines removed just above `lines.lowerBound`.
        case removed
    }

    package var lines: ClosedRange<Int>
    package var kind: Kind
}

/// A problem or a note on a range of the buffer, in buffer coordinates: one the language server
/// reported, or one the editor found itself, such as a member nothing in the project uses.
package struct EditorDiagnostic: Sendable, Hashable {
    package enum Severity: Sendable, Hashable {
        case error
        case warning
        case information
        /// No squiggle: the range shows only its tags.
        case hint
    }

    /// How the range's text is drawn, over its syntax colours.
    package enum Tag: Sendable, Hashable {
        /// Unused code, drawn faded.
        case unnecessary
        /// Struck through.
        case deprecated
    }

    package var start: BufferPosition
    package var end: BufferPosition
    package var severity: Severity
    package var tags: Set<Tag>
    package var message: String

    package init(
        start: BufferPosition,
        end: BufferPosition,
        severity: Severity,
        tags: Set<Tag> = [],
        message: String
    ) {
        self.start = start
        self.end = end
        self.severity = severity
        self.tags = tags
        self.message = message
    }
}

/// The language server of a file, for the status bar.
package enum LanguageStatus: Sendable, Hashable {
    /// No server is configured for the file.
    case none
    case starting(String)
    case indexing(String)
    case ready(String)
    /// The server is missing; the message names the install command.
    case notInstalled(String, message: String)
    case failed(String, reason: String)
    /// The pool stopped the server to keep the number of running servers down; typing, Go to
    /// definition or ``FilesStore/startServer(of:)`` start it again.
    case stoppedByPool(String)
    /// The server crashed ``RestartPolicy/limit`` times within ``RestartPolicy/window`` and is not
    /// started again on its own; `reason` is the last line of its last error.
    /// ``FilesStore/startServer(of:)`` starts it and forgets the crashes.
    case crashedRepeatedly(String, reason: String)
    /// The server is there but the project has not allowed its language servers to run
    /// (``ProjectStore/languageServerTrust``); ``FilesStore/startServer(of:)`` allows them.
    case off(String)

    /// True while the server waits for the project's permission.
    package var isOff: Bool {
        if case .off = self { return true }
        return false
    }

    /// The name of a server that runs, or ran, for the file; `nil` when none is installed or allowed.
    package var runningServerName: String? {
        switch self {
        case .starting(let name), .indexing(let name), .ready(let name), .failed(let name, _),
            .stoppedByPool(let name), .crashedRepeatedly(let name, _):
            name
        case .none, .notInstalled, .off:
            nil
        }
    }
}

extension ExternalChange.Kind {
    /// True when the file is there but no longer text the editor can show.
    package var isUnreadable: Bool {
        if case .unreadable = self { return true }
        return false
    }

    /// True when there is no text on disk to compare with.
    package var isGone: Bool {
        if case .changed = self { return false }
        return true
    }
}
