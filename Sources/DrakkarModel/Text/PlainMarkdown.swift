/// Never for a command or any text the user allows: they allow what they see, to the character.
package enum PlainMarkdown {
    private static let mostScalars = 16_000

    /// Code blocks and tables are left out, unless there is nothing else to show.
    package static func text(_ markdown: String) -> String {
        var blocks = Blocks()
        for line in String(markdown.unicodeScalars.prefix(mostScalars)).split(
            omittingEmptySubsequences: false,
            whereSeparator: \.isNewline
        ) {
            blocks.take(line)
        }
        return blocks.finish()
    }
}

extension PlainMarkdown {
    fileprivate struct Blocks {
        private var lines: [String] = []
        private var leftOut: [String] = []
        /// The lines of one paragraph go together: a mark may open on one and close on the next.
        private var paragraph: [Substring] = []
        private var fence: (mark: Character, length: Int)?
        private var isInTable = false

        mutating func take(_ line: Substring) {
            let line = line.trimmed
            if let fence {
                if let end = Self.fence(line), end.mark == fence.mark, end.length >= fence.length,
                    line.allSatisfy({ $0 == end.mark })
                {
                    self.fence = nil
                } else {
                    leftOut.append(String(line))
                }
                return
            }
            if let start = Self.fence(line) {
                endParagraph()
                fence = start
                return
            }
            if line.isEmpty {
                isInTable = false
                endParagraph()
                if lines.last?.isEmpty == false { lines.append("") }
                return
            }
            if takeTable(line) || Self.isRule(line) || Self.isLinkDefinition(line) { return }
            let (words, startsAnew) = Self.withoutMarker(line)
            if startsAnew { endParagraph() }
            paragraph.append(words)
        }

        mutating func finish() -> String {
            endParagraph()
            while lines.last?.isEmpty == true { lines.removeLast() }
            let shown = lines.isEmpty ? leftOut : lines
            return String(shown.joined(separator: "\n")[...].trimmed)
        }

        private mutating func endParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = Inline(Array(paragraph.joined(separator: "\n"))).text
            paragraph = []
            lines += text.split(separator: "\n").map { String($0.trimmed) }.filter { !$0.isEmpty }
        }

        /// The row of dashes says that the line before it was the table's head.
        private mutating func takeTable(_ line: Substring) -> Bool {
            if isInTable, line.contains("|") {
                leaveOut(row: line)
                return true
            }
            isInTable = false
            guard line.contains("|"), line.contains("-"), line.allSatisfy({ "|-: \t".contains($0) }),
                let head = paragraph.last, head.contains("|")
            else { return false }
            paragraph.removeLast()
            endParagraph()
            leaveOut(row: head)
            isInTable = true
            return true
        }

        private mutating func leaveOut(row: Substring) {
            let cells = row.split(separator: "|").map { Inline(Array($0.trimmed)).text }.filter { !$0.isEmpty }
            leftOut.append(cells.joined(separator: " · "))
        }

        private static func fence(_ line: Substring) -> (mark: Character, length: Int)? {
            guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
            let length = line.prefix { $0 == mark }.count
            guard length >= 3, mark == "~" || !line.dropFirst(length).contains("`") else { return nil }
            return (mark, length)
        }

        private static func isRule(_ line: Substring) -> Bool {
            guard let mark = line.first, "-*_=".contains(mark) else { return false }
            return line.count >= 3 && line.allSatisfy { $0 == mark || $0 == " " }
        }

        private static func isLinkDefinition(_ line: Substring) -> Bool {
            guard line.first == "[", let end = line.firstIndex(of: "]") else { return false }
            let rest = line[end...].dropFirst()
            return rest.first == ":" && rest.dropFirst().trimmed.isAddress
        }

        /// The number of an item stays: the answer may name it.
        private static func withoutMarker(_ line: Substring) -> (words: Substring, startsAnew: Bool) {
            var words = line
            var startsAnew = false
            while words.first == ">" {
                words = words.dropFirst().trimmed
            }
            let heading = words.prefix { $0 == "#" }.count
            if (1...6).contains(heading), words.dropFirst(heading).first?.isWhitespace ?? true {
                words = words.dropFirst(heading).trimmed
                let closing = words.reversed().prefix { $0 == "#" }.count
                if closing > 0, words.dropLast(closing).last?.isWhitespace ?? true {
                    words = words.dropLast(closing).trimmed
                }
                return (words, true)
            }
            if let bullet = words.first, "-*+•".contains(bullet), words.dropFirst().first?.isWhitespace == true {
                words = words.dropFirst().trimmed
                startsAnew = true
            } else {
                let number = words.prefix { $0.isASCII && $0.isNumber }
                let rest = words[number.endIndex...]
                startsAnew =
                    !number.isEmpty && (rest.first == "." || rest.first == ")")
                    && rest.dropFirst().first?.isWhitespace == true
            }
            if startsAnew, let box = ["[ ] ", "[x] ", "[X] "].first(where: words.hasPrefix) {
                words = words.dropFirst(box.count).trimmed
            }
            return (words, startsAnew)
        }
    }
}

extension PlainMarkdown {
    fileprivate struct Inline {
        private struct Run {
            let mark: Character
            var range: Range<Int>
            let mayOpen: Bool
            let mayClose: Bool
        }

        private static let deepest = 4
        private static let longestAddress = 2000

        private let source: [Character]
        private let depth: Int
        private var shown: [Character] = []
        private var runs: [Run] = []

        init(_ source: [Character], depth: Int = 0) {
            self.source = source
            self.depth = depth
            read()
        }

        var text: String {
            var isGone = Set<Int>()
            var open: [Character: [Run]] = [:]
            func leave(_ run: Run) {
                // A pair of stars whose other half was cut off; one alone may be a sign, as in `*.swift`.
                guard run.mark == "*", run.range.count >= 2, run.mayOpen != run.mayClose else { return }
                isGone.formUnion(run.range)
            }
            for var run in runs {
                while run.mayClose, !run.range.isEmpty, var start = open[run.mark]?.popLast() {
                    let length = min(start.range.count, run.range.count)
                    isGone.formUnion(start.range.suffix(length))
                    isGone.formUnion(run.range.prefix(length))
                    start.range = start.range.dropLast(length)
                    run.range = run.range.dropFirst(length)
                    if !start.range.isEmpty { open[run.mark]?.append(start) }
                }
                guard !run.range.isEmpty else { continue }
                if run.mayOpen { open[run.mark, default: []].append(run) } else { leave(run) }
            }
            open.values.joined().forEach(leave)
            return String(shown.enumerated().lazy.filter { !isGone.contains($0.offset) }.map(\.element))
        }

        private mutating func read() {
            let closing = closingBrackets()
            var index = 0
            while index < source.count {
                let character = source[index]
                switch character {
                case "\\" where index + 1 < source.count && source[index + 1].isNewline:
                    index += 1
                case "\\" where index + 1 < source.count && source[index + 1].isASCIIPunctuation:
                    shown.append(source[index + 1])
                    index += 2
                case "`":
                    index = readCode(from: index)
                case "!" where index + 1 < source.count && source[index + 1] == "[":
                    index = readLink(from: index + 1, closing, saysItsPlace: false) ?? keep(at: index)
                case "[":
                    index = readLink(from: index, closing, saysItsPlace: true) ?? keep(at: index)
                case "<":
                    index = readAddress(from: index + 1, isInAngles: true) ?? keep(at: index)
                case "h" where !(index > 0 && source[index - 1].isLetterOrNumber):
                    index = readAddress(from: index, isInAngles: false) ?? keep(at: index)
                case "*", "_", "~":
                    index = readRun(from: index)
                default:
                    index = keep(at: index)
                }
            }
        }

        private mutating func keep(at index: Int) -> Int {
            shown.append(source[index])
            return index + 1
        }

        private mutating func readCode(from start: Int) -> Int {
            let length = lengthOfRun(at: start)
            var index = start + length
            while index < source.count {
                guard source[index] == "`" else {
                    index += 1
                    continue
                }
                let run = lengthOfRun(at: index)
                if run == length {
                    var code = source[(start + length)..<index]
                    if code.count > 2, code.first == " ", code.last == " " { code = code.dropFirst().dropLast() }
                    shown += code
                    return index + length
                }
                index += run
            }
            return start + length
        }

        private mutating func readRun(from start: Int) -> Int {
            let mark = source[start]
            let end = start + lengthOfRun(at: start)
            let place = shown.count
            shown += source[start..<end]
            // `~5 min`, `~/Projects`.
            if mark == "~", end - start != 2 { return end }
            let before = start > 0 ? source[start - 1] : " "
            let after = end < source.count ? source[end] : " "
            let opens = !after.isWhitespace && (!after.isMark || before.isWhitespace || before.isMark)
            let closes = !before.isWhitespace && (!before.isMark || after.isWhitespace || after.isMark)
            // `snake_case`.
            let isOfWords = mark != "_"
            runs.append(
                Run(
                    mark: mark,
                    range: place..<shown.count,
                    mayOpen: opens && (isOfWords || !closes || before.isMark),
                    mayClose: closes && (isOfWords || !opens || after.isMark)
                )
            )
            return end
        }

        private mutating func readLink(from start: Int, _ closing: [Int: Int], saysItsPlace: Bool) -> Int? {
            guard let end = closing[start], end + 1 < source.count else { return nil }
            var address: ArraySlice<Character> = []
            let next: Int
            switch source[end + 1] {
            case "(":
                if let close = closingParenthesis(from: end + 1) {
                    address = source[(end + 2)..<close]
                    next = close + 1
                } else {
                    address = source[(end + 2)...].prefix { !$0.isWhitespace }
                    next = address.endIndex
                }
            // `rows[i][j]` is no link.
            case "[" where start == 0 || !source[start - 1].isLetterOrNumber:
                guard let close = closing[end + 1] else { return nil }
                next = close + 1
            default: return nil
            }
            let words = Array(source[(start + 1)..<end])
            let label = depth < Self.deepest ? Array(Inline(words, depth: depth + 1).text) : words
            if label.allSatisfy(\.isWhitespace) {
                if saysItsPlace { shown += Self.host(of: String(address)[...].trimmed) ?? "" }
            } else {
                shown += label
            }
            return next
        }

        private mutating func readAddress(from start: Int, isInAngles: Bool) -> Int? {
            guard
                source[start...].prefix(8).starts(with: "https://")
                    || source[start...].prefix(7).starts(with: "http://")
            else { return nil }
            var end = start
            while end < source.count, !source[end].isWhitespace, !"<>|\"`".contains(source[end]) { end += 1 }
            if isInAngles {
                guard end < source.count, source[end] == ">" else { return nil }
            } else {
                while end > start, ".,;:!?*_~'»”…)]".contains(source[end - 1]) { end -= 1 }
            }
            guard let host = Self.host(of: String(source[start..<end])[...]) else { return nil }
            shown += host
            return isInAngles ? end + 1 : end
        }

        private static func host(of address: Substring) -> String? {
            guard address.isAddress, let start = address.firstRange(of: "://")?.upperBound else { return nil }
            var host = address[start...].prefix { !"/?#".contains($0) && !$0.isWhitespace }
            if let user = host.lastIndex(of: "@") { host = host[user...].dropFirst() }
            if host.hasPrefix("www.") { host = host.dropFirst(4) }
            return host.isEmpty ? nil : String(host)
        }

        private func lengthOfRun(at start: Int) -> Int {
            source[start...].prefix { $0 == source[start] }.count
        }

        private func closingBrackets() -> [Int: Int] {
            var open: [Int] = []
            var closing: [Int: Int] = [:]
            var index = 0
            while index < source.count {
                switch source[index] {
                case "\\": index += 1
                case "[": open.append(index)
                case "]": open.popLast().map { closing[$0] = index }
                default: break
                }
                index += 1
            }
            return closing
        }

        private func closingParenthesis(from start: Int) -> Int? {
            var depth = 0
            for index in source.indices[start...].prefix(Self.longestAddress) {
                if source[index] == "(" { depth += 1 }
                if source[index] == ")" { depth -= 1 }
                if depth == 0 { return index }
            }
            return nil
        }
    }
}

extension Substring {
    fileprivate var trimmed: Substring {
        guard let start = firstIndex(where: { !$0.isWhitespace }), let end = lastIndex(where: { !$0.isWhitespace })
        else { return "" }
        return self[start...end]
    }

    fileprivate var isAddress: Bool { hasPrefix("https://") || hasPrefix("http://") }
}

extension Character {
    fileprivate var isLetterOrNumber: Bool { isLetter || isNumber }
    fileprivate var isMark: Bool { isPunctuation || isSymbol }
    fileprivate var isASCIIPunctuation: Bool { isASCII && isMark }
}
