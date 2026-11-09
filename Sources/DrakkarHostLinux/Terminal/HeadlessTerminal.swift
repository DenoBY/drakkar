import CGhosttyVT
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

    /// The screen as VT bytes that rebuild it in a fresh terminal of the same size: the grid, its styles and
    /// hyperlinks, the cursor, the modes and Kitty's keyboard flags, the scrollback and soft wraps; then the
    /// title and the progress, which the formatter leaves out.
    ///
    /// The palette is left out: the host's is not the user's theme.
    func snapshot() -> [UInt8] {
        var bytes = formatted()
        bytes += titleSequence()
        bytes += progressSequence()
        return bytes
    }

    private func formatted() -> [UInt8] {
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
        var extras: GhosttyFormatterExtras = GHOSTTY_FORMATTER_EXTRAS_ALL & ~GHOSTTY_FORMATTER_EXTRA_PALETTE
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras)
        var pointer: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &pointer, &count) == GHOSTTY_SUCCESS else { return [] }
        defer { ghostty_free(nil, pointer, count) }
        guard let pointer, count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: count))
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
