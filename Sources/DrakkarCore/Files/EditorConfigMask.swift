import Foundation

/// The mask of an `.editorconfig` section, matched against a path from the file's folder.
///
/// `*` and `?` stay inside one folder, `**` crosses folders, `[a-c]` and `[!a-c]` take one character,
/// `{a,b}` takes either, `{1..3}` a whole number in the range, `\` makes the next character literal. A mask
/// without `/` looks at the file's name at any depth. Characters that open nothing, as in `{single}`, stand for
/// themselves.
///
/// A mask comes from the repository opened, so nothing in it may take long: it is compiled to steps run side by
/// side over the path, without going back, and its nesting is bounded.
package struct EditorConfigMask: Sendable {
    private enum Step: Sendable {
        case character(Character)
        case anyInName
        case anything
        case oneOf(CharacterClass)
        case number(ClosedRange<Int>)
        /// Goes on at both steps.
        case split(Int, Int)
        case jump(Int)
        case match
    }

    private struct CharacterClass: Sendable {
        var isNegated: Bool
        var ranges: [ClosedRange<Character>]

        func contains(_ character: Character) -> Bool {
            if character == "/" { return false }
            return ranges.contains { $0.contains(character) } != isNegated
        }
    }

    /// Longest mask read: the format asks for at least 1024 characters.
    private static let longest = 4096
    /// Deepest nesting of `{}`: compiling goes down one call per level.
    private static let deepest = 32
    /// Most digits a number of `{1..3}` can have and still fit in `Int`.
    private static let longestNumber = 18

    private let steps: [Step]

    /// Compiles a mask; `nil` for one too long or nested too deep.
    package init?(_ mask: String) {
        guard mask.count <= Self.longest else { return nil }
        var pattern = Array(mask)
        if !pattern.contains("/") {
            pattern = Array("**/") + pattern
        } else if pattern.first == "/" {
            pattern.removeFirst()
        }
        var compiler = Compiler(pattern: pattern)
        guard compiler.sequence(pattern.indices, depth: 0) else { return nil }
        compiler.steps.append(.match)
        steps = compiler.steps
    }

    /// Returns whether the mask takes a path, `/` between its folders.
    package func matches(_ path: String) -> Bool {
        let text = Array(path)
        var waiting = [[Int]](repeating: [], count: text.count + 1)
        waiting[0] = [0]
        for position in 0...text.count {
            var seen = [Bool](repeating: false, count: steps.count)
            while let index = waiting[position].popLast() {
                if seen[index] { continue }
                seen[index] = true
                if case .match = steps[index], position == text.count { return true }
                advance(from: index, at: position, in: text, into: &waiting)
            }
        }
        return false
    }

    /// Puts the steps that follow one on the list of the position they are reached at.
    private func advance(from index: Int, at position: Int, in text: [Character], into waiting: inout [[Int]]) {
        switch steps[index] {
        case .split(let first, let second):
            waiting[position] += [first, second]
        case .jump(let target):
            waiting[position].append(target)
        case .match:
            break
        case .number(let range):
            for length in Self.numberLengths(in: text[position...], within: range) {
                waiting[position + length].append(index + 1)
            }
        case .character, .anyInName, .anything, .oneOf:
            if position < text.count, Self.step(steps[index], takes: text[position]) {
                waiting[position + 1].append(index + 1)
            }
        }
    }

    private static func step(_ step: Step, takes character: Character) -> Bool {
        switch step {
        case .character(let expected): character == expected
        case .anyInName: character != "/"
        case .anything: true
        case .oneOf(let set): set.contains(character)
        case .split, .jump, .match, .number: false
        }
    }

    /// Returns how long the numbers at the start of a text are that the range takes, `0012` not being one.
    private static func numberLengths(in text: ArraySlice<Character>, within range: ClosedRange<Int>) -> [Int] {
        let sign = text.first == "-" || text.first == "+" ? 1 : 0
        let digits = text.dropFirst(sign).prefix { $0.isASCII && $0.isNumber }.prefix(longestNumber)
        guard !digits.isEmpty else { return [] }
        var lengths: [Int] = []
        for count in 1...digits.count {
            if count > 1, digits.first == "0" { break }
            let written = String(text.prefix(sign + count))
            if let number = Int(written), range.contains(number) { lengths.append(sign + count) }
        }
        return lengths
    }

    private struct Compiler {
        let pattern: [Character]
        var steps: [Step] = []

        /// Compiles a part of the mask.
        ///
        /// - Returns: False when `{}` nest too deep.
        mutating func sequence(_ range: Range<Int>, depth: Int) -> Bool {
            var index = range.lowerBound
            while index < range.upperBound {
                switch pattern[index] {
                case "\\":
                    let isLast = index + 1 == range.upperBound
                    steps.append(.character(isLast ? "\\" : pattern[index + 1]))
                    index += isLast ? 1 : 2
                case "?":
                    steps.append(.anyInName)
                    index += 1
                case "*":
                    index = stars(at: index, in: range)
                case "[":
                    index = bracket(at: index, before: range.upperBound)
                case "{":
                    guard let next = brace(at: index, before: range.upperBound, depth: depth) else { return false }
                    index = next
                default:
                    steps.append(.character(pattern[index]))
                    index += 1
                }
            }
            return true
        }

        /// Compiles what a `[` opens, or the `[` alone when it opens nothing.
        ///
        /// - Returns: The index to go on from.
        private mutating func bracket(at open: Int, before end: Int) -> Int {
            if let close = set(at: open, before: end) { return close + 1 }
            steps.append(.character("["))
            return open + 1
        }

        /// Compiles what a `{` opens, or the `{` alone when it opens nothing.
        ///
        /// - Returns: The index to go on from; `nil` when `{}` nest too deep.
        private mutating func brace(at open: Int, before end: Int, depth: Int) -> Int? {
            if let close = closingBrace(of: open, before: end) {
                let inside = (open + 1)..<close
                let branches = topLevelBranches(of: inside)
                if branches.count > 1 {
                    guard depth < EditorConfigMask.deepest, alternatives(branches, depth: depth + 1) else { return nil }
                    return close + 1
                }
                if let numbers = numberRange(in: inside) {
                    steps.append(.number(numbers))
                    return close + 1
                }
            }
            steps.append(.character("{"))
            return open + 1
        }

        /// Compiles `*`, `**`, or `**/` right after a `/` or at the start, which takes no folder at all too:
        /// `a/**/b` takes `a/b`.
        private mutating func stars(at index: Int, in range: Range<Int>) -> Int {
            var end = index
            while end < range.upperBound, pattern[end] == "*" { end += 1 }
            let crosses = end - index >= 2
            let atFolderStart = index == range.lowerBound || pattern[index - 1] == "/"
            if crosses, atFolderStart, end < range.upperBound, pattern[end] == "/" {
                let optional = steps.count
                steps.append(.jump(0))
                loop(.anything)
                steps.append(.character("/"))
                steps[optional] = .split(optional + 1, steps.count)
                return end + 1
            }
            loop(crosses ? .anything : .anyInName)
            return end
        }

        /// Compiles any number of one step.
        private mutating func loop(_ step: Step) {
            let start = steps.count
            steps.append(.split(start + 1, start + 3))
            steps.append(step)
            steps.append(.jump(start))
        }

        /// Compiles `[…]` at an index.
        ///
        /// - Returns: The index of its `]`; `nil` when there is none before `end` or a `/` comes first, so the `[` is literal.
        private mutating func set(at open: Int, before end: Int) -> Int? {
            var index = open + 1
            let isNegated = index < end && (pattern[index] == "!" || pattern[index] == "^")
            if isNegated { index += 1 }
            var members: [Character] = []
            var escaped: [Bool] = []
            while index < end, pattern[index] != "]" {
                if pattern[index] == "/" { return nil }
                if pattern[index] == "\\", index + 1 < end {
                    index += 1
                    escaped.append(true)
                } else {
                    escaped.append(false)
                }
                members.append(pattern[index])
                index += 1
            }
            guard index < end else { return nil }
            var ranges: [ClosedRange<Character>] = []
            var member = 0
            while member < members.count {
                let first = members[member]
                let isRange = member + 2 < members.count && members[member + 1] == "-" && !escaped[member + 1]
                if isRange, first <= members[member + 2] {
                    ranges.append(first...members[member + 2])
                    member += 3
                } else {
                    ranges.append(first...first)
                    member += 1
                }
            }
            steps.append(.oneOf(CharacterClass(isNegated: isNegated, ranges: ranges)))
            return index
        }

        /// Returns the `}` that closes the `{` at an index, none before `end` leaving the `{` literal.
        private func closingBrace(of open: Int, before end: Int) -> Int? {
            var depth = 0
            var index = open
            while index < end {
                switch pattern[index] {
                case "\\": index += 1
                case "{": depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 { return index }
                default: break
                }
                index += 1
            }
            return nil
        }

        /// Returns the parts of `{…}` between its own commas.
        private func topLevelBranches(of inside: Range<Int>) -> [Range<Int>] {
            var branches: [Range<Int>] = []
            var start = inside.lowerBound
            var depth = 0
            var index = inside.lowerBound
            while index < inside.upperBound {
                switch pattern[index] {
                case "\\": index += 1
                case "{": depth += 1
                case "}": depth -= 1
                case "," where depth == 0:
                    branches.append(start..<index)
                    start = index + 1
                default: break
                }
                index += 1
            }
            branches.append(start..<inside.upperBound)
            return branches
        }

        private mutating func alternatives(_ branches: [Range<Int>], depth: Int) -> Bool {
            var exits: [Int] = []
            for (number, branch) in branches.enumerated() {
                let isLast = number == branches.count - 1
                let choice = steps.count
                if !isLast { steps.append(.jump(0)) }
                guard sequence(branch, depth: depth) else { return false }
                if !isLast {
                    exits.append(steps.count)
                    steps.append(.jump(0))
                    steps[choice] = .split(choice + 1, steps.count)
                }
            }
            for exit in exits { steps[exit] = .jump(steps.count) }
            return true
        }

        /// Reads `1..3` or `-3..3`; the ends can come in either order.
        private func numberRange(in inside: Range<Int>) -> ClosedRange<Int>? {
            let text = String(pattern[inside])
            guard let dots = text.range(of: ".."),
                let low = Self.number(text[..<dots.lowerBound]),
                let high = Self.number(text[dots.upperBound...])
            else { return nil }
            return min(low, high)...max(low, high)
        }

        private static func number(_ text: Substring) -> Int? {
            let digits = text.first == "-" || text.first == "+" ? text.dropFirst() : text
            guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(text)
        }
    }
}
