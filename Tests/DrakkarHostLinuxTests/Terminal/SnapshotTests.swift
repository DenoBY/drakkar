import CGhosttyVT
import DrakkarProtocol
import Testing

@testable import DrakkarHostLinux

/// A session's snapshot replayed into a fresh terminal of the same size gives the same screen, and stays the same
/// after both are resized.
struct SnapshotTests {
    static let wide = TerminalSize(cols: 120, rows: 40)
    static let narrow = TerminalSize(cols: 100, rows: 30)

    /// Lines of every length up to twice the width, some longer than it.
    static var lines: [UInt8] {
        (0..<60).flatMap { index -> [UInt8] in
            let length = 40 + (index * 37) % 200
            let text = "line \(index) " + String(repeating: "abcdefghij", count: 30)
            return Array(text.utf8.prefix(length)) + Array("\r\n".utf8)
        }
    }

    /// Lines of wide characters, which reflow with a spacer at the right edge.
    static var wideCharacters: [UInt8] {
        (0..<40).flatMap { index -> [UInt8] in
            Array(("w " + String(repeating: "x\u{4E2D}\u{4E2D}", count: 10 + index)).utf8) + Array("\r\n".utf8)
        }
    }

    /// Lines in colour with a coloured blank tail.
    static var styled: [UInt8] {
        (0..<40).flatMap { index -> [UInt8] in
            Array(
                ("\u{1B}[1;32m" + String(repeating: "b", count: 90 + index * 2) + "\u{1B}[0m   \u{1B}[44m  \u{1B}[0m")
                    .utf8
            )
                + Array("\r\n".utf8)
        }
    }

    @Test(arguments: [lines, wideCharacters, styled])
    func softWrapsSurviveAShrinkAndAWiden(content: [UInt8]) throws {
        let host = try HeadlessTerminal(size: Self.wide)
        host.feed(content)
        host.resize(Self.narrow)
        let client = try HeadlessTerminal(size: Self.narrow)
        client.feed(host.snapshot())
        #expect(Grid(client) == Grid(host))
        host.resize(Self.wide)
        client.resize(Self.wide)
        #expect(Grid(client) == Grid(host))
        #expect(Grid(client).totalRows == Grid(host).totalRows)
    }

    @Test
    func snapshotKeepsTheCursorTheModesAndTheAlternateScreen() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed(
            Array(
                "before\r\n\u{1B}[?2004h\u{1B}[?1h\u{1B}[?1004h\u{1B}[?1049h\u{1B}[2J\u{1B}[5;7Hon the other screen"
                    .utf8
            )
        )
        let client = try HeadlessTerminal(size: Self.narrow)
        client.feed(host.snapshot())
        let replayed = Grid(client)
        #expect(replayed == Grid(host))
        #expect(replayed.screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE)
        #expect(replayed.cursor == Grid(host).cursor)
        for mode: UInt16 in [2004, 1, 1004] {
            #expect(client.mode(mode) == true, "mode \(mode)")
        }
    }

    @Test
    func snapshotKeepsTheScrollbackAndThePendingWrap() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed((1...500).flatMap { Array("row \($0)\r\n".utf8) })
        // Exactly a row wide: the next character wraps.
        host.feed(Array(String(repeating: "z", count: Int(Self.narrow.cols)).utf8))
        let client = try HeadlessTerminal(size: Self.narrow)
        client.feed(host.snapshot())
        #expect(Grid(client) == Grid(host))
        host.feed(Array("next".utf8))
        client.feed(Array("next".utf8))
        #expect(Grid(client) == Grid(host))
        #expect(Grid(client).totalRows > 500)
    }

    @Test
    func screenSnapshotRebuildsTheScreenAndKeepsTheClientsScrollback() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed((1...300).flatMap { Array("row \($0)\r\n".utf8) })
        let client = try HeadlessTerminal(size: Self.narrow)
        client.feed(host.snapshot())
        // The client falls behind: what it missed of the output is dropped.
        host.feed((301...600).flatMap { Array("row \($0)\r\n".utf8) })
        host.feed(Array("\u{1B}[1;31mred\u{1B}[0m\u{1B}[?2004h\u{1B}[12;8Hhere".utf8))
        client.feed(Array("\u{1B}[?1h\u{1B}[?1049hstale".utf8))
        let before = Grid(client).totalRows
        let snapshot = host.snapshot(.screen)
        client.feed(snapshot)
        #expect(screenText(client) == screenText(host))
        #expect(Grid(client).cursor == Grid(host).cursor)
        #expect(Grid(client).screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY)
        #expect(client.mode(2004) == true)
        #expect(client.mode(1) == false)
        #expect(Grid(client).totalRows >= before)
        #expect(snapshot.count < 8 * 1024, "a screen's size, not the scrollback's: \(snapshot.count) bytes")
        host.feed(Array(" more".utf8))
        client.feed(Array(" more".utf8))
        #expect(screenText(client) == screenText(host))
    }

    @Test
    func screenSnapshotOfTheAlternateScreenReplacesTheClientsOwn() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed(Array("shell\r\n\u{1B}[?1049h\u{1B}[2J\u{1B}[3;4Hfull screen".utf8))
        let client = try HeadlessTerminal(size: Self.narrow)
        client.feed(Array("old prompt\r\n".utf8))
        client.feed(host.snapshot(.screen))
        #expect(Grid(client).screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE)
        #expect(screenText(client) == screenText(host))
        #expect(Grid(client).cursor == Grid(host).cursor)
    }

    @Test
    func snapshotEndsWithTheTitleAndTheProgress() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed(Array("\u{1B}]2;build \u{07}\u{1B}]9;4;1;50\u{07}text".utf8))
        let snapshot = host.snapshot()
        #expect(snapshot.ends(with: Array("\u{1B}]2;build \u{07}\u{1B}]9;4;1;50\u{07}".utf8)))
        host.feed(Array("\u{1B}]9;4;0\u{07}".utf8))
        #expect(host.snapshot().ends(with: Array("\u{1B}]2;build \u{07}".utf8)))
    }

    @Test
    func onlyATerminalWithoutClientsAnswersQueries() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed(Array("\u{1B}[c".utf8))
        #expect(!host.takeAnswers().isEmpty)
        host.answersQueries = false
        host.feed(Array("\u{1B}[c".utf8))
        #expect(host.takeAnswers().isEmpty)
    }

    @Test
    func partsOfAnEmojiShareItsCellsAsInTheAppAlsoAfterAReset() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        for reset in ["", "\u{1B}[?2027l\u{1B}c"] {
            host.feed(Array("\(reset)\r\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}".utf8))
            #expect(Grid(host).cursor == [2, 0])
        }
        #expect(!host.snapshot().containsText("?2027"))
    }

    @Test
    func screensUnderAProgramComeBackOnceItLeaves() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed((1...60).flatMap { Array("row \($0)\r\n".utf8) })
        host.feed(Array("\u{1B}[3m$ vim\u{1B}[?1049h\u{1B}[2J\u{1B}[0m\u{1B}[9;9Hinside".utf8))
        let (whole, behind) = (try HeadlessTerminal(size: Self.narrow), try HeadlessTerminal(size: Self.narrow))
        whole.feed(host.snapshot())
        behind.feed(Array("\u{1B}[?1049h\u{1B}[>31u\u{1B}[41mstale".utf8))
        behind.feed(host.snapshot(.screen))
        for terminal in [host, whole, behind] {
            #expect(Grid(terminal).screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE)
            terminal.feed(Array("\u{1B}[?1049lleft".utf8))
        }
        #expect(Grid(whole) == Grid(host))
        #expect(whole.snapshot() == host.snapshot())
        #expect(behind.snapshot(.screen) == host.snapshot(.screen))
        #expect(screenText(host).hasSuffix("$ vimleft"))
    }

    @Test
    func writeUntilGroundStopsRightAfterTheSequence() throws {
        let host = try HeadlessTerminal(size: Self.narrow)
        host.feed(Array("text\u{1B}[3".utf8))
        #expect(!host.isAtGround)
        let rest = Array("1mred".utf8)
        let taken = rest.withUnsafeBufferPointer { host.writeUntilGround($0) }
        #expect(taken == 2)
        #expect(host.isAtGround)
    }
}

/// What a test compares of a terminal: its text with the soft wraps, the rows, the cursor and the screen.
struct Grid: Equatable {
    var text: String
    var unwrapped: String
    var totalRows: Int
    var cursor: [UInt16]
    var screen: GhosttyTerminalScreen

    init(_ terminal: HeadlessTerminal) {
        text = plain(terminal.terminal, unwrap: false)
        unwrapped = plain(terminal.terminal, unwrap: true)
        var rows = 0
        _ = ghostty_terminal_get(terminal.terminal, GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, &rows)
        totalRows = rows
        var x: UInt16 = 0
        var y: UInt16 = 0
        _ = ghostty_terminal_get(terminal.terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x)
        _ = ghostty_terminal_get(terminal.terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y)
        cursor = [x, y]
        var active = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal.terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &active)
        screen = active
    }
}

/// The rows the cursor can move in, as plain text.
private func screenText(_ terminal: HeadlessTerminal) -> String {
    var start = GhosttyGridRef()
    var end = GhosttyGridRef()
    let size = terminal.size
    let first = GhosttyPoint(
        tag: GHOSTTY_POINT_TAG_ACTIVE,
        value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: 0, y: 0))
    )
    let last = GhosttyPoint(
        tag: GHOSTTY_POINT_TAG_ACTIVE,
        value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: size.cols - 1, y: UInt32(size.rows) - 1))
    )
    _ = ghostty_terminal_grid_ref(terminal.terminal, first, &start)
    _ = ghostty_terminal_grid_ref(terminal.terminal, last, &end)
    var selection = GhosttySelection(start: start, end: end, rectangle: false)
    return plain(terminal.terminal, unwrap: false, selection: &selection)
}

private func plain(_ terminal: GhosttyTerminal, unwrap: Bool, selection: UnsafeMutablePointer<GhosttySelection>? = nil)
    -> String
{
    var made: GhosttyFormatter?
    guard ghostty_formatter_terminal_new(nil, &made, terminal) == GHOSTTY_SUCCESS, let formatter = made else {
        return ""
    }
    defer { ghostty_formatter_free(formatter) }
    var emit = GHOSTTY_FORMATTER_FORMAT_PLAIN
    var unwrapped = unwrap
    _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
    _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrapped)
    if let selection { _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, selection) }
    var pointer: UnsafeMutablePointer<UInt8>?
    var count = 0
    guard ghostty_formatter_format_alloc(formatter, nil, &pointer, &count) == GHOSTTY_SUCCESS, let pointer else {
        return ""
    }
    defer { ghostty_free(nil, pointer, count) }
    return String(validating: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self) ?? ""
}

extension HeadlessTerminal {
    func feed(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { write($0) }
    }

    /// Whether a DEC private mode is set.
    func mode(_ number: UInt16) -> Bool? {
        var value = false
        let mode = ghostty_mode_new(number, false)
        var config = GhosttyTerminalModeConfig(mode: mode, value: false)
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS else { return nil }
        value = config.value
        return value
    }
}

extension Array where Element == UInt8 {
    func containsText(_ text: String) -> Bool { firstRange(of: Array(text.utf8)) != nil }

    func ends(with suffix: [UInt8]) -> Bool {
        count >= suffix.count && Array(self[(count - suffix.count)...]) == suffix
    }
}
