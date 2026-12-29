import AppKit
import DrakkarTerminalRig
import DrakkarTestSupport
import Testing

@testable import DrakkarTerminal

@Suite(.hangGuard)
struct TerminalScrollbackTapTests {
    @Test("Output, a clear, a new size and rows pushed out between two parts lose no row and bring none twice")
    func changesBetweenParts() async {
        await #expect(processExitsWith: .success) { try await Self.checkChanges() }
    }

    @Test("A program that exits between two parts still leaves the whole scrollback and its last output")
    func exitBetweenParts() async {
        await #expect(processExitsWith: .success) { try await Self.checkExit() }
    }

    @Test("A copy closed between two parts ends, and the next one brings the whole scrollback")
    func closeBetweenParts() async {
        await #expect(processExitsWith: .success) { try await Self.checkClose() }
    }

    private static let grid = TerminalGridSize(columns: 90, rows: 30)
    private static let filled = 4000

    private enum Change: CaseIterable {
        case output
        case clearThenOutput
        case clearCommandThenOutput
        case resetThenOutput
        case alternateScreen
        case startPushedOut
        case allPushedOut
        case moreRows
        case fewerRows
        case moreRowsAndBack
        case fewerColumns

        var sizes: [TerminalGridSize] {
            switch self {
            case .moreRows: [TerminalGridSize(columns: grid.columns, rows: 45)]
            case .fewerRows: [TerminalGridSize(columns: grid.columns, rows: 12)]
            case .moreRowsAndBack: [TerminalGridSize(columns: grid.columns, rows: 45), grid]
            case .fewerColumns: [TerminalGridSize(columns: 61, rows: grid.rows)]
            default: []
            }
        }
    }

    @MainActor
    private static func checkChanges() async throws {
        let rig = try TerminalSurfaceRig()
        for (seed, change) in Change.allCases.enumerated() {
            var rows = NumberedRows(seed: UInt64(seed + 1), columns: grid.columns)
            let original = try await rig.screen(grid)
            let copy = try await rig.screen(grid)
            try original.show("\u{1B}c" + rows.next(filled))
            _ = try await original.settle()
            let tap = try #require(original.view.openTap(from: .scrollback))
            await tap.readFirstPart()
            try await make(change, in: original, &rows)

            let first = try #require(await tap.next())
            let rest = try await tap.pieces(through: original.settle())
            original.view.closeTap(tap)
            try await copy.replay([first] + rest)
            _ = try await copy.settle()
            try await compare(original, copy, change)
            if change == .alternateScreen {
                for screen in [original, copy] {
                    try screen.show("\u{1B}[?1049l")
                    _ = try await screen.settle()
                }
                try await compare(original, copy, change)
            }
        }
    }

    @MainActor
    private static func make(
        _ change: Change,
        in screen: TerminalSurfaceRig.Screen,
        _ rows: inout NumberedRows
    ) async throws {
        for size in change.sizes {
            screen.view.holdGrid(size)
            _ = try await screen.settle()
            try screen.show("\u{1B}7\u{1B}[1;50H!\u{1B}8")
        }
        switch change {
        case .output: try screen.show(rows.next(300))
        case .clearThenOutput: try screen.show("\u{1B}[3J" + rows.next(1500))
        case .clearCommandThenOutput: try screen.show("\u{1B}[H\u{1B}[2J\u{1B}[3J" + rows.next(1500))
        case .resetThenOutput: try screen.show("\u{1B}c" + rows.next(1500))
        case .alternateScreen: try screen.show(rows.next(5) + "\u{1B}[?1049h\u{1B}[32mover it\u{1B}[7;9H")
        case .startPushedOut: try screen.show(rows.next(7000, isShort: true))
        case .allPushedOut: try screen.show(rows.next(20000, isShort: true))
        default: break
        }
        _ = try await screen.settle()
    }

    @MainActor
    private static func compare(
        _ original: TerminalSurfaceRig.Screen,
        _ copy: TerminalSurfaceRig.Screen,
        _ change: Change
    ) async throws {
        let expected = try await lines(of: original)
        let shown = try await lines(of: copy)
        #expect(min(expected.count, shown.count) > grid.rows)
        if change == .startPushedOut || change == .allPushedOut {
            // libghostty drops whole pages of old rows, which end at different rows in the two.
            let count = min(expected.count, shown.count) - 1
            #expect(difference(expected.suffix(count), shown.suffix(count)) == nil, "\(change)")
        } else {
            #expect(expected.count == shown.count, "\(change)")
            #expect(difference(expected[...], shown[...]) == nil, "\(change)")
        }
        let numbers = NumberedRows.numbers(in: shown)
        let jump = zip(numbers, numbers.dropFirst()).first { $1 != $0 + 1 }.map { "\($0) then \($1)" }
        #expect(!numbers.isEmpty && jump == nil, "\(change)")
    }

    private static func difference(_ expected: ArraySlice<String>, _ shown: ArraySlice<String>) -> String? {
        zip(expected, shown).first { $0 != $1 }.map { "\($0) was shown as \($1)" }
    }

    @MainActor
    private static func lines(of screen: TerminalSurfaceRig.Screen) async throws -> [String] {
        let tap = try #require(screen.view.openTap(from: .scrollback))
        defer { screen.view.closeTap(tap) }
        guard case .snapshot(.scrollback, let bytes, _) = await tap.next() else {
            Issue.record("no snapshot")
            return []
        }
        // The formatter writes the pen anew at each page, and the pages of the two end at different rows.
        let pens = try Regex("\u{1B}\\[[0-9;:]*m")
        return try #require(String(bytes: bytes, encoding: .utf8)).replacing(pens, with: "")
            .components(separatedBy: "\r\n")
    }

    @MainActor
    private static func checkExit() async throws {
        let rig = try TerminalSurfaceRig()
        let view = try rig.terminal(
            running: "seq -f '#%.0f ' 1 9000; printf '\\033]2;ready\\007'; read line; printf 'last words'"
        )
        view.start(grid: TerminalGridSize(columns: 200, rows: 24))
        #expect(await eventually { view.title == "ready" })
        let tap = try #require(view.openTap(from: .scrollback))
        await tap.readFirstPart()
        view.write([0x0D])
        #expect(await eventually { view.processExited })
        try await Task.sleep(for: TerminalView.tapExitGrace * 2)
        guard case .snapshot(.scrollback, let bytes, _) = await tap.next() else {
            Issue.record("no snapshot")
            return
        }
        let lines = String(bytes: bytes, encoding: .utf8)?.components(separatedBy: "\r\n") ?? []
        #expect(NumberedRows.numbers(in: lines) == Array(1...9000))
        var output: [UInt8] = []
        while let piece = await tap.next() {
            if case .output(let bytes) = piece { output += bytes }
        }
        #expect(output.contains(Array("last words".utf8)))
    }

    @MainActor
    private static func checkClose() async throws {
        let rig = try TerminalSurfaceRig()
        var rows = NumberedRows(seed: 1, columns: grid.columns)
        let screen = try await rig.screen(grid)
        try screen.show("\u{1B}c" + rows.next(filled))
        _ = try await screen.settle()
        let tap = try #require(screen.view.openTap(from: .scrollback))
        await tap.readFirstPart()
        screen.view.closeTap(tap)
        #expect(await tap.next() == nil)
        let numbers = try await NumberedRows.numbers(in: lines(of: screen))
        #expect(numbers.count == filled && numbers.last == filled)
    }
}

extension TerminalTap {
    @MainActor
    fileprivate func readFirstPart() async {
        let first = Task { await next() }
        while !isGathering, !Task.isCancelled { await Task.yield() }
        first.cancel()
        #expect(await first.value == nil)
        #expect(isGathering)
    }
}

extension TerminalSurfaceRig.Screen {
    fileprivate func replay(_ pieces: [TerminalTap.Piece]) async throws {
        for piece in pieces {
            switch piece {
            case .snapshot(_, let bytes, let size):
                try await take(size)
                try show(bytes)
            case .output(let bytes): try show(bytes)
            case .resized: Issue.record("a size came after the snapshot")
            }
        }
    }

    /// libghostty changes the size on a thread of its own, but a snapshot comes only once it has.
    private func take(_ size: TerminalGridSize) async throws {
        view.holdGrid(size)
        let tap = try #require(view.openTap())
        #expect(await tap.next() != nil)
        view.closeTap(tap)
    }
}

private struct NumberedRows {
    private static let words = [
        "a", "word", "relay", "сокет", "日本語", "✅", "👨‍👩‍👧‍👦", "🇯🇵", "naïve", "한국어", "漢", "────", "0123456789",
    ]

    private var last = 0
    private var state: UInt64
    private let columns: Int

    init(seed: UInt64, columns: Int) {
        state = seed
        self.columns = columns
    }

    static func numbers(in lines: [String]) -> [Int] {
        lines.compactMap { line in
            guard let mark = line.lastIndex(of: "#") else { return nil }
            return Int(line[line.index(after: mark)...].prefix { $0 != " " })
        }
    }

    mutating func next(_ count: Int, isShort: Bool = false) -> String {
        (0..<count).map { _ in
            last += 1
            return "\u{1B}[0m#\(last) \(isShort ? "" : content())\r\n"
        }.joined()
    }

    private mutating func content() -> String {
        switch random(9) {
        case 0: return ""
        case 1: return String(repeating: "=", count: columns * (1 + random(3)) - "\(last)".count - 2 + random(3) - 1)
        case 2: return String(repeating: random(2) == 0 ? "漢" : "漢x", count: columns * (1 + random(2)))
        case 3: return "\u{1B}[\(random(columns))Cfar"
        case 4: return "\t\ttab"
        default:
            return (0..<random(25)).map { _ in
                (random(5) == 0 ? "\u{1B}[\(random(2));3\(random(8))m" : "") + Self.words[random(Self.words.count)]
                    + " "
            }.joined()
        }
    }

    private mutating func random(_ limit: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(limit))
    }
}
