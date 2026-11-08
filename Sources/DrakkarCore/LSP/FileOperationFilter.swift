import DrakkarModel
import Foundation

/// A server's interest in a file operation: one entry of a `fileOperations` registration.
package struct FileOperationFilter: Sendable, Hashable {
    /// What the pattern applies to.
    package enum Kind: String, Sendable, Hashable {
        case file, folder
    }

    /// The URI scheme covered; `nil` for any.
    package var scheme: String?
    /// The pattern: `**`, `*`, `?`, `{a,b}`, `[a-z]` and `[!a-z]`.
    package var glob: String
    /// `nil` for files and folders alike.
    package var kind: Kind?
    package var ignoreCase: Bool

    package init(scheme: String? = nil, glob: String, kind: Kind? = nil, ignoreCase: Bool = false) {
        self.scheme = scheme
        self.glob = glob
        self.kind = kind
        self.ignoreCase = ignoreCase
    }

    /// Reads one entry of `filters`.
    ///
    /// A kind it does not know covers both; `nil` without a glob.
    package init?(json: JSONValue) {
        guard let pattern = json["pattern"], let glob = pattern["glob"]?.stringValue else { return nil }
        self.init(
            scheme: json["scheme"]?.stringValue,
            glob: glob,
            kind: pattern["matches"]?.stringValue.flatMap(Kind.init(rawValue:)),
            ignoreCase: pattern["options"]?["ignoreCase"]?.boolValue ?? false
        )
    }

    /// Tells whether the filter covers an absolute path of the local disk.
    ///
    /// The whole path is matched, as VS Code's client does, so `*.ts` alone covers nothing and
    /// `**/*.ts` covers every TypeScript file. Hidden files count like any other.
    ///
    /// - Parameters:
    ///   - path: The absolute path; for a rename, the old one.
    ///   - isFolder: Whether it is a folder.
    /// - Returns: True when the filter covers the path.
    package func matches(path: String, isFolder: Bool) -> Bool {
        if let scheme, scheme.lowercased() != "file" { return false }
        if let kind, (kind == .folder) != isFolder { return false }
        return PathGlob.matches(
            glob: ignoreCase ? glob.lowercased() : glob,
            path: ignoreCase ? path.lowercased() : path
        )
    }
}

/// The glob syntax of the LSP specification, matched in time polynomial in the pattern and path.
private enum PathGlob {
    /// Alternatives one pattern expands to at most; `{a,b}{a,b}…` from a server must not hang the app.
    static let alternativesLimit = 256

    private enum Segment {
        /// `**`: any number of path segments, none included.
        case anyDepth
        case name([Token])
    }

    private enum Token {
        case character(Character)
        /// `?`.
        case anyCharacter
        /// `*`: any number of characters of one segment, none included.
        case anyRun
        case set(singles: Set<Character>, ranges: [ClosedRange<Character>], negated: Bool)

        func accepts(_ character: Character) -> Bool {
            switch self {
            case .character(let expected): expected == character
            case .anyCharacter, .anyRun: true
            case .set(let singles, let ranges, let negated):
                (singles.contains(character) || ranges.contains { $0.contains(character) }) != negated
            }
        }
    }

    static func matches(glob: String, path: String) -> Bool {
        let names = path.split(separator: "/").map { Array($0) }
        return alternatives(of: glob).contains { alternative in
            let segments = alternative.split(separator: "/").map { text in
                text == "**" ? Segment.anyDepth : .name(tokens(of: Array(text)))
            }
            return walk(segments, over: names) { step in
                if case .anyDepth = step { true } else { false }
            } accepts: { segment, name in
                guard case .name(let tokens) = segment else { return false }
                return walk(tokens, over: name) { step in
                    if case .anyRun = step { true } else { false }
                } accepts: {
                    $0.accepts($1)
                }
            }
        }
    }

    /// Whether `steps` consume all of `items`: each takes one item, a run takes any number.
    private static func walk<Step, Item>(
        _ steps: [Step],
        over items: [Item],
        isRun: (Step) -> Bool,
        accepts: (Step, Item) -> Bool
    ) -> Bool {
        var reachable = [Bool](repeating: false, count: items.count + 1)
        reachable[0] = true
        for step in steps {
            var next = [Bool](repeating: false, count: items.count + 1)
            if isRun(step) {
                var seen = false
                for index in reachable.indices {
                    seen = seen || reachable[index]
                    next[index] = seen
                }
            } else {
                for index in items.indices where reachable[index] && accepts(step, items[index]) {
                    next[index + 1] = true
                }
            }
            reachable = next
        }
        return reachable[items.count]
    }

    /// Expands `{a,b}` groups, nested ones too; a pattern past the limit has no alternatives.
    private static func alternatives(of glob: String) -> [String] {
        var pending = [glob]
        var done: [String] = []
        while let next = pending.popLast() {
            let characters = Array(next)
            guard let group = firstGroup(in: characters) else {
                done.append(next)
                continue
            }
            let head = String(characters[..<group.range.lowerBound])
            let tail = String(characters[group.range.upperBound...])
            pending += group.options.map { head + $0 + tail }
            if done.count + pending.count > alternativesLimit { return [] }
        }
        return done
    }

    /// The first closed `{…}`; a `{` that never closes stands for itself.
    private static func firstGroup(in characters: [Character]) -> (range: Range<Int>, options: [String])? {
        for start in characters.indices where characters[start] == "{" {
            var depth = 0
            var optionStart = start + 1
            var options: [String] = []
            for index in start..<characters.count {
                switch characters[index] {
                case "{":
                    depth += 1
                case ",":
                    guard depth == 1 else { continue }
                    options.append(String(characters[optionStart..<index]))
                    optionStart = index + 1
                case "}":
                    depth -= 1
                    guard depth == 0 else { continue }
                    options.append(String(characters[optionStart..<index]))
                    return (start..<(index + 1), options)
                default:
                    break
                }
            }
        }
        return nil
    }

    private static func tokens(of text: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        while index < text.count {
            switch text[index] {
            case "*":
                tokens.append(.anyRun)
            case "?":
                tokens.append(.anyCharacter)
            case "[":
                if let (set, end) = characterSet(in: text, opening: index) {
                    tokens.append(set)
                    index = end
                } else {
                    tokens.append(.character("["))
                }
            case let character:
                tokens.append(.character(character))
            }
            index += 1
        }
        return tokens
    }

    /// Reads `[…]` opening at an index; `nil` when it never closes, so `[` stands for itself.
    ///
    /// A `]` right after the opening is a member. A backwards range such as `[z-a]` holds nothing.
    /// - Returns: The token and the index of the closing `]`.
    private static func characterSet(in text: [Character], opening: Int) -> (Token, Int)? {
        var index = opening + 1
        let negated = index < text.count && (text[index] == "!" || text[index] == "^")
        if negated { index += 1 }
        let first = index
        var singles = Set<Character>()
        var ranges: [ClosedRange<Character>] = []
        while index < text.count, text[index] != "]" || index == first {
            if index + 2 < text.count, text[index + 1] == "-", text[index + 2] != "]" {
                if text[index] <= text[index + 2] { ranges.append(text[index]...text[index + 2]) }
                index += 3
            } else {
                singles.insert(text[index])
                index += 1
            }
        }
        guard index < text.count else { return nil }
        return (.set(singles: singles, ranges: ranges, negated: negated), index)
    }
}
