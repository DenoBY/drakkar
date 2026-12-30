import CGhosttyVT
import DrakkarHost
import DrakkarModel
import DrakkarProtocol

/// A terminal without a screen, on libghostty-vt: it takes every byte the program writes, so a client that
/// attaches gets the screen as it is, scrollback and modes included.
///
/// Not thread-safe: one owner, such as the session's actor, makes every call.
final class HeadlessTerminal {
    /// The bytes of scrollback it keeps: Ghostty's default `scrollback-limit`, which the surfaces of the app use.
    static let scrollbackBytes = 10_000_000

    /// The cell size in pixels a size report gives while no surface answers it.
    private static let cellWidth: UInt32 = 8
    private static let cellHeight: UInt32 = 16

    /// The libghostty-vt terminal; the tests read its grid to compare it with a replayed snapshot.
    let terminal: GhosttyTerminal
    private let effects: Effects
    private(set) var size: TerminalSize

    /// - Throws: `SystemError` when libghostty-vt cannot make a terminal.
    init(size: TerminalSize) throws(SystemError) {
        var made: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &made, size.cols, size.rows) == GHOSTTY_SUCCESS, let made else {
            throw SystemError("ghostty_terminal_new", path: nil, reason: "fails")
        }
        terminal = made
        self.size = size
        effects = Effects()
        _ = ghostty_terminal_resize(terminal, size.cols, size.rows, Self.cellWidth, Self.cellHeight)
        // The surfaces of the app join the parts of an emoji by default: the cells of a line would differ without it.
        var graphemes = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &graphemes)
        var limit = Self.scrollbackBytes
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &limit)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(effects).toOpaque())
        let writePTY: GhosttyTerminalWritePtyFn = { _, userdata, data, count in
            guard let userdata, let data else { return }
            Unmanaged<Effects>.fromOpaque(userdata).takeUnretainedValue().answered(
                UnsafeBufferPointer(start: data, count: count)
            )
        }
        let progress: GhosttyTerminalProgressReportFn = { _, userdata, report in
            guard let userdata, let report else { return }
            Unmanaged<Effects>.fromOpaque(userdata).takeUnretainedValue().progress = report.pointee
        }
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_WRITE_PTY,
            unsafeBitCast(writePTY, to: UnsafeRawPointer.self)
        )
        _ = ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT,
            unsafeBitCast(progress, to: UnsafeRawPointer.self)
        )
    }

    deinit {
        ghostty_terminal_free(terminal)
    }

    /// Whether the stream is between sequences: a snapshot taken there is followed by whole sequences.
    var isAtGround: Bool {
        var ground = false
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground)
        return ground
    }

    /// Takes bytes the program wrote.
    func write(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        ghostty_terminal_vt_write(terminal, base, bytes.count)
    }

    /// Takes the bytes up to the first point where the stream is at ground.
    ///
    /// - Returns: How many it took: all of them when the stream does not reach ground in them.
    func writeUntilGround(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return 0 }
        var stop = GhosttyTerminalWriteStop()
        stop.size = MemoryLayout<GhosttyTerminalWriteStop>.size
        let boundary = UInt32(GHOSTTY_TERMINAL_BOUNDARY_GROUND.rawValue)
        _ = ghostty_terminal_vt_write_until(terminal, base, bytes.count, boundary, &stop)
        return stop.consumed
    }

    /// Takes the client's size.
    func resize(_ size: TerminalSize) {
        guard size != self.size else { return }
        self.size = size
        _ = ghostty_terminal_resize(terminal, size.cols, size.rows, Self.cellWidth, Self.cellHeight)
    }

    /// Whether it answers the program's queries (DA1, XTVERSION, DECRQM…) itself: only while no client is
    /// attached, whose surface answers them; one side answers, never both.
    var answersQueries: Bool {
        get { effects.answersQueries }
        set { effects.answersQueries = newValue }
    }

    /// The answers to queries written since the last call, for the program's input.
    func takeAnswers() -> [UInt8] {
        effects.takeAnswers()
    }

    /// VT bytes that rebuild the terminal in a client's terminal of the same size: the grid, its styles and
    /// hyperlinks, the cursor, the modes and Kitty's keyboard flags, the scrollback and soft wraps as `scope`
    /// says; then the title and the progress, which the formatter leaves out.
    ///
    /// The bytes start with the reset the scope needs. The palette is left out: the host's is not the user's
    /// theme. Under the alternate screen the primary one goes first, as it shows once the program leaves.
    func snapshot(_ scope: TerminalSnapshotScope = .scrollback) -> [UInt8] {
        snapshot(answering: scope).bytes
    }

    func snapshot(answering asked: TerminalSnapshotScope) -> (scope: TerminalSnapshotScope, bytes: [UInt8]) {
        let primary = primaryUnderTheAlternate(asked)
        defer { if let primary { ghostty_terminal_free(primary) } }
        var scope = asked
        if case .tail(let rows) = asked, Self.scrollbackRows(of: primary ?? terminal) <= rows { scope = .scrollback }
        var bytes = scope == .screen ? TerminalReset.keepingScrollback : TerminalReset.whole
        if let primary { bytes += Self.formatted(primary, scope, Self.screenExtras) }
        bytes += Self.formatted(terminal, scope, GHOSTTY_FORMATTER_EXTRAS_ALL & ~GHOSTTY_FORMATTER_EXTRA_PALETTE)
        bytes += titleSequence()
        bytes += progressSequence()
        return (scope, bytes)
    }

    private static let screenExtras =
        GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_STYLE | GHOSTTY_FORMATTER_EXTRA_HYPERLINK
        | GHOSTTY_FORMATTER_EXTRA_PROTECTION | GHOSTTY_FORMATTER_EXTRA_KITTY_KEYBOARD | GHOSTTY_FORMATTER_EXTRA_CHARSETS

    /// The formatter writes the active screen alone, so a copy of the terminal, for the caller to free, leaves the
    /// alternate one.
    private func primaryUnderTheAlternate(_ scope: TerminalSnapshotScope) -> GhosttyTerminal? {
        var active = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &active)
        guard active == GHOSTTY_TERMINAL_SCREEN_ALTERNATE, let copy = copy(scope) else { return nil }
        let leave = Array("\u{1B}[?1049l".utf8)
        ghostty_terminal_vt_write(copy, leave, leave.count)
        return copy
    }

    private func copy(_ scope: TerminalSnapshotScope) -> GhosttyTerminal? {
        var pointer: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_snapshot_encode_alloc(terminal, nil, &pointer, &count) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_free(nil, pointer, count) }
        var made: GhosttySnapshotDecoder?
        guard ghostty_snapshot_decoder_new_buf(nil, &made, pointer, count) == GHOSTTY_SUCCESS, let decoder = made
        else { return nil }
        defer { ghostty_snapshot_decoder_free(decoder) }
        var images: UInt64 = 0
        _ = ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_KITTY_IMAGE_STORAGE_LIMIT, &images)
        var copy: GhosttyTerminal?
        let result =
            scope == .screen
            ? ghostty_snapshot_decoder_ready(decoder, &copy) : ghostty_snapshot_decoder_decode(decoder, &copy)
        return result == GHOSTTY_SUCCESS ? copy : nil
    }

    private static func formatted(
        _ terminal: GhosttyTerminal,
        _ scope: TerminalSnapshotScope,
        _ extras: GhosttyFormatterExtras
    ) -> [UInt8] {
        var made: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &made, terminal) == GHOSTTY_SUCCESS, let formatter = made else {
            return []
        }
        defer { ghostty_formatter_free(formatter) }
        var emit = GHOSTTY_FORMATTER_FORMAT_VT
        // Trimming drops the trailing blank rows the last scroll left, which belong to the layout.
        var trim = false
        // A wrapped line comes out whole, so the client's terminal wraps it again and knows it for one line:
        // a row written out with its own newline would not join its next one when the window widens.
        var unwrap = true
        var extras = extras
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras)
        if scope != .scrollback, var selection = rows(of: scope, in: terminal) {
            _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        }
        var pointer: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &pointer, &count) == GHOSTTY_SUCCESS else { return [] }
        defer { ghostty_free(nil, pointer, count) }
        guard let pointer, count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    /// The rows the cursor can move in, under those of the scrollback a tail takes.
    private static func rows(of scope: TerminalSnapshotScope, in terminal: GhosttyTerminal) -> GhosttySelection? {
        var cols: UInt16 = 0
        var rows: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &cols)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &rows)
        guard cols > 0, rows > 0 else { return nil }
        var start = GhosttyGridRef()
        var end = GhosttyGridRef()
        var first = GhosttyPoint(
            tag: GHOSTTY_POINT_TAG_ACTIVE,
            value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: 0, y: 0))
        )
        if case .tail(let above) = scope {
            first.tag = GHOSTTY_POINT_TAG_SCREEN
            first.value.coordinate.y = UInt32(max(scrollbackRows(of: terminal) - above, 0))
        }
        let last = GhosttyPoint(
            tag: GHOSTTY_POINT_TAG_ACTIVE,
            value: GhosttyPointValue(
                coordinate: GhosttyPointCoordinate(x: cols - 1, y: UInt32(rows) - 1)
            )
        )
        guard ghostty_terminal_grid_ref(terminal, first, &start) == GHOSTTY_SUCCESS,
            ghostty_terminal_grid_ref(terminal, last, &end) == GHOSTTY_SUCCESS
        else { return nil }
        return GhosttySelection(start: start, end: end, rectangle: false)
    }

    private static func scrollbackRows(of terminal: GhosttyTerminal) -> Int {
        var rows = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows)
        return rows
    }

    /// OSC 2 with the program's title, without the control bytes a title must not hold.
    private func titleSequence() -> [UInt8] {
        var title = GhosttyString(ptr: nil, len: 0)
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &title) == GHOSTTY_SUCCESS,
            let pointer = title.ptr, title.len > 0
        else { return [] }
        let text = UnsafeBufferPointer(start: pointer, count: title.len).filter { $0 >= 0x20 && $0 != 0x7f }
        return Array("\u{1b}]2;".utf8) + text + [0x07]
    }

    /// OSC 9;4 with the last progress the program reported, none when it removed it.
    private func progressSequence() -> [UInt8] {
        guard let report = effects.progress, report.state != GHOSTTY_TERMINAL_PROGRESS_STATE_REMOVE else { return [] }
        let value = report.progress >= 0 ? ";\(report.progress)" : ""
        return Array("\u{1b}]9;4;\(report.state.rawValue)\(value)\u{07}".utf8)
    }
}

/// What the terminal's callbacks keep: they run inside its writes, on its owner's thread.
private final class Effects {
    var answersQueries = true
    var progress: GhosttyTerminalProgressReport?
    private var answers: [UInt8] = []

    func answered(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard answersQueries else { return }
        answers.append(contentsOf: bytes)
    }

    func takeAnswers() -> [UInt8] {
        defer { answers = [] }
        return answers
    }
}
