import DrakkarHost
import DrakkarProtocol
import Testing

package protocol PlayedTerminal: Sendable {
    var source: any TerminalSource { get }

    func print(_ text: String) async throws
    func resizeWindow(_ size: TerminalSize) async
    func typedText() async -> String
    func programSize() async -> TerminalSize
    func finish() async
}

package struct TerminalSourceContract: Sendable, CustomTestStringConvertible {
    package let testDescription: String
    package let check: @Sendable (any PlayedTerminal) async throws -> Void

    package static let all = [
        Self(testDescription: "a copy starts with the screen and goes on without a hole", check: goesOn),
        Self(testDescription: "what is typed and held comes in order, before the copy opened after it", check: ordered),
        Self(testDescription: "a held size outlasts the window's and gives way to its last", check: held),
        Self(testDescription: "a new size stands at its own place in the output", check: resized),
        Self(testDescription: "the scrollback comes when asked for, whatever else is asked", check: scrollback),
        Self(testDescription: "a tail holds the last rows and drops no output", check: tail),
        Self(testDescription: "a copy opened later ends the one before and is not ended by it", check: reopened),
        Self(testDescription: "a terminal that ends gives all it wrote", check: finished),
    ]

    private static let narrow = TerminalSize(cols: 49, rows: 20)
    private static let window = TerminalSize(cols: 120, rows: 40)

    private static func goesOn(_ terminal: any PlayedTerminal) async throws {
        try await terminal.print("before")
        let copy = try #require(await terminal.source.openCopy())
        guard case .snapshot(.screen, let screen, let size) = await copy.next() else {
            Issue.record("a copy starts with no snapshot of the screen")
            return
        }
        #expect(!screen.isEmpty)
        #expect(await terminal.programSize() == size)
        let lines = (0..<500).map { "line \($0) \u{42F}\u{1F600}\r\n" }
        for line in lines { try await terminal.print(line) }
        #expect(await copy.output(of: lines.joined().utf8.count) == lines.joined())
        copy.close()
        #expect(await copy.next() == nil)
    }

    private static func ordered(_ terminal: any PlayedTerminal) async throws {
        let sizes = (0..<20).map { TerminalSize(cols: 40 + $0, rows: 20) }
        for (number, size) in sizes.enumerated() {
            terminal.source.write(Array("\(number) ".utf8))
            terminal.source.hold(size)
        }
        let copy = try #require(await terminal.source.openCopy())
        guard case .snapshot(_, _, let size) = await copy.next() else {
            Issue.record("no snapshot")
            return
        }
        #expect(size == sizes.last)
        let all = (0..<20).map { "\($0) " }.joined()
        #expect(await eventually { await terminal.typedText() == all })
    }

    private static func held(_ terminal: any PlayedTerminal) async throws {
        terminal.source.hold(narrow)
        #expect(await eventually { await terminal.programSize() == narrow })
        await terminal.resizeWindow(TerminalSize(cols: 90, rows: 30))
        await terminal.resizeWindow(window)
        #expect(await terminal.programSize() == narrow)
        terminal.source.hold(nil)
        #expect(await eventually { await terminal.programSize() == window })
        await terminal.resizeWindow(TerminalSize(cols: 90, rows: 30))
        #expect(await eventually { await terminal.programSize() == TerminalSize(cols: 90, rows: 30) })
    }

    private static func resized(_ terminal: any PlayedTerminal) async throws {
        let copy = try #require(await terminal.source.openCopy())
        _ = await copy.next()
        try await terminal.print("wide")
        #expect(await copy.output(of: 4) == "wide")
        terminal.source.hold(narrow)
        #expect(await copy.next() == .resized(narrow))
        try await terminal.print("narrow")
        #expect(await copy.output(of: 6) == "narrow")
        copy.requestSnapshot(.screen)
        guard case .snapshot(.screen, _, narrow) = await copy.next() else {
            Issue.record("no screen of the new size")
            return
        }
    }

    private static func scrollback(_ terminal: any PlayedTerminal) async throws {
        let lines = (0..<400).map { "row \($0)\r\n" }
        for line in lines { try await terminal.print(line) }
        let copy = try #require(await terminal.source.openCopy())
        for asked in [[TerminalSnapshotScope.scrollback], [.scrollback, .screen], [.screen, .scrollback]] {
            for scope in asked { copy.requestSnapshot(scope) }
            var pieces: [TerminalPiece] = []
            while !pieces.contains(where: \.hasScrollback), let piece = await copy.next() { pieces.append(piece) }
            guard case .snapshot(.scrollback, let bytes, _) = pieces.last else {
                Issue.record("no scrollback after \(asked)")
                return
            }
            #expect(String(validating: bytes, as: UTF8.self)?.contains("row 3\r\n") == true)
        }
        try await terminal.print("on")
        #expect(await copy.output(of: 2) == "on")
    }

    private static func tail(_ terminal: any PlayedTerminal) async throws {
        for number in 0..<400 { try await terminal.print("row \(number)\r\n") }
        let copy = try #require(await terminal.source.openCopy())
        _ = await copy.next()
        try await terminal.print("one ")
        copy.requestSnapshot(.tail(rows: 50))
        try await terminal.print("two")
        var (output, tails) = ("", [String]())
        while !output.contains("two") || tails.isEmpty, let piece = await copy.next() {
            switch piece {
            case .output(let bytes): output += String(validating: bytes, as: UTF8.self) ?? ""
            case .snapshot(.tail(rows: 50), let bytes, _): tails.append(String(validating: bytes, as: UTF8.self) ?? "")
            case .snapshot, .resized, .gap: Issue.record("neither the tail nor output: \(piece)")
            }
        }
        #expect(output == "one two")
        for asked in [5000, .max] {
            copy.requestSnapshot(.tail(rows: asked))
            guard case .snapshot(.scrollback, let bytes, _) = await copy.next() else {
                Issue.record("a scrollback shorter than \(asked) rows is not whole")
                return
            }
            let whole = String(validating: bytes, as: UTF8.self) ?? ""
            let tail = try #require(tails.first)
            let first = try #require(tail.firstRange(of: "row ")), last = try #require(tail.firstRange(of: "row 399"))
            let rows = tail[first.lowerBound..<last.upperBound]
            #expect(whole.contains(rows))
            #expect((50...170).contains(rows.split(separator: "\r\n").count))
        }
        copy.close()
    }

    private static func reopened(_ terminal: any PlayedTerminal) async throws {
        let first = try #require(await terminal.source.openCopy())
        _ = await first.next()
        let second = try #require(await terminal.source.openCopy())
        #expect(await first.next() == nil)
        first.close()
        _ = await second.next()
        try await terminal.print("on")
        #expect(await second.output(of: 2) == "on")
    }

    private static func finished(_ terminal: any PlayedTerminal) async throws {
        let copy = try #require(await terminal.source.openCopy())
        _ = await copy.next()
        try await terminal.print("last words")
        await terminal.finish()
        #expect(await copy.output(of: 10) == "last words")
        #expect(await copy.next() == nil)
        #expect(await eventually { await terminal.source.openCopy() == nil })
        terminal.source.write(Array("late".utf8))
        terminal.source.hold(narrow)
    }
}

extension TerminalPiece {
    fileprivate var hasScrollback: Bool { if case .snapshot(.scrollback, _, _) = self { true } else { false } }
}

extension TerminalCopy {
    package func output(of count: Int) async -> String {
        var bytes: [UInt8] = []
        while bytes.count < count, case .output(let more) = await next() { bytes += more }
        return String(validating: bytes, as: UTF8.self) ?? "\(bytes)"
    }
}
