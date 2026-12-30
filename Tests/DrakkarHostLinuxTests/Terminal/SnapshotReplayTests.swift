import DrakkarHost
import DrakkarProtocol
import DrakkarTestSupport
import Testing

@testable import DrakkarHostLinux

struct SnapshotReplayTests {
    @Test(arguments: 0..<12)
    func snapshotAnywhereGoesOnAsTheTerminalItself(seed: UInt64) throws {
        var random = SeededRandom(seed: seed)
        var program = PlayedProgram(random: random)
        let replay = try SnapshotReplay(size: TerminalSize(cols: 80, rows: 24))
        for _ in 0..<10 {
            try replay.check(program.session(), cuts: 4, &random)
        }
        #expect(replay.checks == 80 && replay.underAlternate > 0)
        #expect(replay.faults.isEmpty, "\(replay.faults.first ?? "")")
    }

    @Test(arguments: [false, true])
    func tailHoldsTheLastRowsAndSaysWhenItHoldsAll(isUnderAlternate: Bool) throws {
        let size = TerminalSize(cols: 40, rows: 10)
        let host = try HeadlessTerminal(size: size)
        for number in 0..<300 {
            let text = String(repeating: "x", count: number % 90)
            host.feed(Array("\u{1B}[3\(number % 8)mrow \(number)\u{1B}[0m \(text)\r\n".utf8))
        }
        let whole = Grid(host)
        if isUnderAlternate { host.feed(Array("\u{1B}[?1049hfullscreen".utf8)) }
        let above = whole.totalRows - Int(size.rows)
        for rows in [1, 100, above - 1, above, above + 1, 20_000] {
            let (scope, bytes) = host.snapshot(answering: .tail(rows: rows))
            #expect(scope == (rows < above ? .tail(rows: rows) : .scrollback))
            let copy = try HeadlessTerminal(size: size)
            copy.feed(bytes)
            #expect(Grid(copy).screen == Grid(host).screen)
            if isUnderAlternate { copy.feed(Array("\u{1B}[?1049l".utf8)) }
            let grid = Grid(copy)
            #expect(grid.totalRows == min(rows, above) + Int(size.rows))
            #expect(whole.text.hasSuffix(grid.text))
            #expect(grid.cursor == whole.cursor)
        }
    }
}

final class SnapshotReplay {
    private let host: HeadlessTerminal
    private let behind: HeadlessTerminal
    private(set) var checks = 0
    private(set) var underAlternate = 0
    private(set) var faults: [String] = []

    init(size: TerminalSize) throws {
        host = try HeadlessTerminal(size: size)
        behind = try HeadlessTerminal(size: size)
    }

    func check(_ output: [UInt8], cuts: Int, _ random: inout some RandomNumberGenerator) throws {
        let points =
            (0..<2 * cuts - 1).map { _ in Int.random(in: 0...output.count, using: &random) }.sorted() + [output.count]
        var at = 0
        var clients: [(HeadlessTerminal, TerminalSnapshotScope)] = []
        func feed(to point: Int) {
            guard point > at else { return }
            let bytes = Array(output[at..<point])
            for terminal in [host] + clients.map(\.0) { terminal.feed(bytes) }
            at = point
        }
        func feedToGround() {
            while !host.isAtGround, at < output.count { feed(to: at + 1) }
        }
        for cut in 0..<cuts {
            feed(to: points[2 * cut])
            feedToGround()
            if host.isUnderAlternate { underAlternate += 1 }
            let fresh = try HeadlessTerminal(size: host.size)
            fresh.feed(host.snapshot(.scrollback))
            behind.feed(host.snapshot(.screen))
            clients = [(fresh, .scrollback), (behind, .screen)]
            feed(to: points[2 * cut + 1])
            feedToGround()
            compare(clients, "after \(at) bytes")
            clients = []
        }
    }

    private func compare(_ clients: [(HeadlessTerminal, TerminalSnapshotScope)], _ place: String) {
        for (client, scope) in clients {
            checks += 1
            let (theirs, ours) = (Grid(client), Grid(host))
            let isSameGrid = scope == .scrollback ? theirs == ours : theirs.cursor == ours.cursor
            if !isSameGrid || client.state(scope) != host.state(scope) {
                faults.append(
                    "\(scope) \(place): rows \(theirs.totalRows) and \(ours.totalRows), cursor \(theirs.cursor) and "
                        + "\(ours.cursor), \(Self.firstDifference(client.state(scope), host.state(scope)))"
                )
            }
        }
    }

    private static func firstDifference(_ first: String, _ second: String) -> String {
        let lines = [first, second].map { $0.split(separator: "\r\n", omittingEmptySubsequences: false) }
        guard let row = zip(lines[0], lines[1]).enumerated().first(where: { $0.element.0 != $0.element.1 }) else {
            return "the same up to the shorter"
        }
        return "line \(row.offset): \(row.element.0.debugDescription) and \(row.element.1.debugDescription)"
    }
}

extension HeadlessTerminal {
    fileprivate var isUnderAlternate: Bool { mode(1049) == true }

    fileprivate func state(_ scope: TerminalSnapshotScope) -> String {
        let text = String(validating: snapshot(scope), as: UTF8.self) ?? ""
        var link: Substring = ""
        return text.split(separator: "\u{1B}]8;", omittingEmptySubsequences: false).enumerated().reduce("") {
            let end = $1.offset > 0 ? $1.element.firstRange(of: "\u{1B}\\")?.upperBound : nil
            guard let end else { return $0 + $1.element }
            defer { link = $1.element[..<end] }
            return $0 + (link == $1.element[..<end] ? "" : "<link \($1.element[..<end])>") + $1.element[end...]
        }
    }
}

struct PlayedProgram {
    private static let words = [
        "relay", "\u{441}\u{43E}\u{43A}\u{435}\u{442}", "\u{65E5}\u{672C}\u{8A9E}", "\u{2705}",
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", "\u{1F1EF}\u{1F1F5}", "e\u{301}",
        "\u{2764}\u{FE0F}", "1\u{FE0F}\u{20E3}", "\u{2502}\u{2500}", "\u{D55C}\u{AD6D}\u{C5B4}", "retry",
    ]
    private var random: SeededRandom

    init(random: SeededRandom) { self.random = random }

    mutating func session() -> [UInt8] {
        let output =
            switch number(0..<3) {
            case 0: shellOutput()
            case 1: editorOutput()
            default: agentOutput()
            }
        return Array(output.utf8)
    }

    private mutating func number(_ range: Range<Int>) -> Int { Int.random(in: range, using: &random) }

    private mutating func word() -> String {
        let styles = [
            "1", "2", "3", "4", "4:3", "7", "9", "31", "92", "38;5;208", "48;5;24", "38;2;9;90;200", "48;2;20;80;80",
        ]
        let word = Self.words[number(0..<Self.words.count)]
        switch number(0..<10) {
        case 0: return "\u{1B}]8;;https://example.com/\(number(0..<9))\u{1B}\\\(word)\u{1B}]8;;\u{1B}\\"
        case 1..<5: return "\u{1B}[\(styles[number(0..<styles.count)])m\(word)\u{1B}[0m"
        default: return word
        }
    }

    private mutating func line(_ most: Int) -> String {
        (0..<number(1..<most)).map { _ in word() }.joined(separator: " ")
    }
}

extension PlayedProgram {
    fileprivate mutating func shellOutput() -> String {
        var output = "\r\n\u{1B}[?2004h"
        for _ in 0..<number(5..<30) {
            switch number(0..<8) {
            case 0: output += "\u{1B}[H\u{1B}[2J"
            case 1: output += "\u{1B}]0;\(number(0..<99))\u{7}"
            case 2: output += "progress 10%\rprogress 100%\u{1B}[K\r\n"
            case 3: output += String(repeating: "x", count: number(60..<240)) + "\r\n"
            case 4: output += "\u{1B}[41m red \u{1B}[K\u{1B}[0m\r\n"
            default: output += line(24) + "\r\n"
            }
        }
        return output + "\u{1B}[32mme\u{1B}[0m$ "
    }

    fileprivate mutating func editorOutput() -> String {
        var output = "\u{1B}[?1049h\u{1B}[?1h\u{1B}[H\u{1B}[2J"
        for _ in 0..<number(4..<30) {
            switch number(0..<4) {
            case 0: output += "\u{1B}[2;20r\u{1B}[20;1H\r\n\u{1B}[r"
            case 1: output += "\u{1B}[24;1H\u{1B}[7m -- INSERT -- \u{1B}[K\u{1B}[0m"
            case 2: output += "\u{1B}[\(number(2..<20));1H\u{1B}[\(number(1..<4))\(["L", "M"][number(0..<2)])"
            default: output += "\u{1B}[\(number(1..<20));1H\u{1B}[K\u{1B}[33m\(number(1..<99))\u{1B}[0m \(line(6))"
            }
        }
        return output + "\u{1B}[?1l\u{1B}[?1049l"
    }

    fileprivate mutating func agentOutput() -> String {
        var output = "\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h\u{1B}[?1004h\u{1B}[>5u\u{1B}[H\u{1B}[2J"
        for frame in 0..<number(3..<40) {
            output += "\u{1B}[?2026h\u{1B}[1;1H\u{1B}[48;2;50;50;90m frame \(frame) \u{1B}[K\u{1B}[0m"
            for _ in 0..<number(1..<5) {
                let tails = ["", "\u{1B}[K", "\u{1B}[48;5;52m\u{1B}[K\u{1B}[0m", "\u{1B}[3X", "\u{1B}[2P"]
                output += "\u{1B}[\(number(2..<19));\(number(1..<50))H\(line(4))\(tails[number(0..<tails.count)])"
            }
            output += "\u{1B}[21;1H> prompt\u{1B}[K\u{1B}[?25\(frame.isMultiple(of: 5) ? "l" : "h")\u{1B}[?2026l"
        }
        return output
            + "\u{1B}[<u\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[?1004l\u{1B}[?25h\u{1B}[?1049l"
    }
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
