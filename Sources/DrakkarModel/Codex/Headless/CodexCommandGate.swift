#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Holds the commands of a run to those its automation turned on: Codex has no setting for them, and the sandbox under
/// it only says where they write.
///
/// What it can't read for sure it refuses.
package struct CodexCommandGate: Sendable, Hashable {
    /// The prefixes turned on, such as `git log`; none leaves only the commands that read.
    package var allowed: [String]

    package init(allowed: [String]) {
        self.allowed = allowed
    }

    /// Returns why the call a `PreToolUse` hook was given may not run, `nil` when it may.
    package func refusal(ofCall input: Data) -> String? {
        guard let call = try? JSONDecoder().decode(JSONValue.self, from: input),
            let tool = call["tool_name"]?.stringValue
        else { return "Drakkar could not read this call." }
        if tool == CodexTools.patch || tool.hasPrefix("mcp__") { return nil }
        guard let command = call["tool_input"]?["command"]?.stringValue else {
            return tool == CodexTools.shell ? "Drakkar could not read this command." : nil
        }
        return refusal(of: command)
    }

    func refusal(of command: String) -> String? {
        if Self.isPatch(command) { return nil }
        guard let commands = ShellCommands.simple(in: command) else {
            return "Not allowed in this automation: redirects, substitutions, variables in braces and background "
                + "commands. \(whatRuns)"
        }
        guard let refused = commands.first(where: { !runs($0) }) else { return nil }
        return "Not allowed in this automation: \(refused.map(\.text).joined(separator: " ")). \(whatRuns)"
    }

    private var whatRuns: String {
        let listed = allowed.isEmpty ? "" : "\(allowed.joined(separator: ", ")), and "
        return "It runs only \(listed)commands that read, such as cat, ls, rg and sed -n. Write files in data/ with "
            + "apply_patch."
    }

    private func runs(_ words: [ShellCommands.Word]) -> Bool {
        let isListed = allowed.contains { listed in
            let start = listed.split(separator: " ").map(String.init)
            return words.count >= start.count && zip(words, start).allSatisfy { $0.isLiteral && $0.text == $1 }
        }
        return isListed || CodexReadingCommands.contain(words)
    }

    /// Codex itself makes a patch written as a command, and the sandbox holds what it writes.
    private static func isPatch(_ command: String) -> Bool {
        let lines = command.trimming(.whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first?.wholeMatch(of: /apply_patch <<\s?(['"])(\w+)\1/) else { return false }
        let end = first.output.2
        return lines.dropFirst().firstIndex { $0 == end } == lines.indices.last
    }
}

/// The commands that only read, whatever words they get but the ones named here.
private enum CodexReadingCommands {
    private static let any: Set<String> = [
        "[", "basename", "cat", "cmp", "comm", "cut", "date", "df", "diff", "dirname", "du", "echo", "false", "file",
        "head", "jq", "ls", "nl", "paste", "printf", "pwd", "realpath", "seq", "shasum", "stat", "tail", "test", "tr",
        "true", "uname", "uniq", "wc", "which",
    ]
    /// The words that start a program or write a file, by the start of the word.
    private static let refused: [String: [String]] = [
        "egrep": ["--f", "--p"], "fgrep": ["--f", "--p"], "grep": ["--f", "--p"],
        "find": ["-exec", "-ok", "-delete", "-f"],
        "rg": ["--pre", "--hostname-bin", "--search-zip"],
        "sort": ["--co", "--o", "-o"],
    ]

    static func contain(_ words: [ShellCommands.Word]) -> Bool {
        guard let name = words.first, name.isLiteral else { return false }
        let rest = words.dropFirst()
        if any.contains(name.text) { return true }
        if name.text == "sed" { return isPrinting(rest) }
        guard let refused = refused[name.text] else { return false }
        return rest.allSatisfy { word in
            // A pattern of the shell or a variable may stand for any word.
            word.isLiteral && !refused.contains { word.text.hasPrefix($0) }
                && !(name.text == "rg" && word.text.wholeMatch(of: /-[A-Za-z0-9]*z.*/) != nil)
        }
    }

    /// Of `sed` only `sed -n 1,20p`: its scripts write files and start programs.
    private static func isPrinting(_ words: ArraySlice<ShellCommands.Word>) -> Bool {
        guard words.count >= 2, words.allSatisfy(\.isLiteral), words.first?.text == "-n" else { return false }
        let rest = words.dropFirst()
        return rest.first?.text.wholeMatch(of: /(\d+(,(\d+|\$))?p;?)+/) != nil
            && rest.dropFirst().allSatisfy { !$0.text.hasPrefix("-") }
    }
}

/// The simple commands of a line for `sh` or `zsh`.
enum ShellCommands {
    struct Word: Hashable, Sendable {
        var text = ""
        /// Whether the shell gives the command this very text.
        var isLiteral = true
    }

    /// Returns the commands of `line` in their order, by their words; `nil` for a line that does more than run them one
    /// after another or through pipes, or that can't be read for sure.
    static func simple(in line: String) -> [[Word]]? {
        var reader = Reader(rest: line[...])
        return reader.read()
    }

    private struct Reader {
        var rest: Substring
        private var commands: [[Word]] = []
        private var words: [Word] = []
        private var word: Word?

        init(rest: Substring) { self.rest = rest }

        mutating func read() -> [[Word]]? {
            while let next = rest.popFirst() {
                guard take(next) else { return nil }
            }
            endCommand()
            return commands.isEmpty ? nil : commands
        }

        private mutating func take(_ next: Character) -> Bool {
            switch next {
            case "'": return takeSingleQuoted()
            case "\"": return takeDoubleQuoted()
            case ">": return takeRedirect()
            case "$": return takeVariable()
            case "\\":
                guard let escaped = rest.popFirst() else { return false }
                if !escaped.isNewline { add(escaped) }
                return true
            case " ", "\t":
                endWord()
                return true
            case ";", "\n", "|", "&": return takeSeparator(next)
            default: return takePlain(next)
            }
        }

        private mutating func takeSeparator(_ next: Character) -> Bool {
            let isDoubled = rest.first == next || (next == "|" && rest.first == "&")
            if next == "&", !isDoubled { return false }
            if isDoubled, next == "|" || next == "&" { rest.removeFirst() }
            endCommand()
            return true
        }

        private mutating func takePlain(_ next: Character) -> Bool {
            // A shell takes the line breaks but `\n` for a part of a word.
            guard !next.isNewline, !"`()<{}#!^".contains(next) else { return false }
            add(next, isLiteral: !"*?[]~=".contains(next) || isPlain(next))
            return true
        }

        /// `[` alone is a command, and `=` stands for itself inside a word.
        private func isPlain(_ character: Character) -> Bool {
            switch character {
            case "[", "]": word == nil && (rest.first.map(\.isWhitespace) ?? true)
            case "=": word != nil
            default: false
            }
        }

        private mutating func takeSingleQuoted() -> Bool {
            word = word ?? Word()
            while let next = rest.popFirst() {
                if next == "'" { return true }
                add(next)
            }
            return false
        }

        private mutating func takeDoubleQuoted() -> Bool {
            word = word ?? Word()
            while let next = rest.popFirst() {
                switch next {
                case "\"": return true
                case "`": return false
                case "$": guard takeVariable() else { return false }
                case "\\":
                    guard let escaped = rest.popFirst() else { return false }
                    if !"\"\\$`".contains(escaped) { add("\\") }
                    add(escaped)
                default: add(next)
                }
            }
            return false
        }

        /// A name alone; a `$` before anything but a name, a brace or a parenthesis is itself.
        private mutating func takeVariable() -> Bool {
            guard let next = rest.first, next != "(", next != "{", next != "[", next != "'" else {
                if rest.first == nil { add("$") }
                return rest.first == nil
            }
            add("$", isLiteral: !(next.isASCII && (next.isLetter || next.isNumber || "_*@#?$!-".contains(next))))
            return true
        }

        /// Only `/dev/null` and the other stream take what a command prints.
        private mutating func takeRedirect() -> Bool {
            if let stream = word, stream.isLiteral, stream.text.wholeMatch(of: /[12]/) != nil { word = nil }
            guard word == nil else { return false }
            guard let match = rest.prefixMatch(of: />?\s?\/dev\/null(?=$|[\s;|&])|&[12](?=$|[\s;|&])/) else {
                return false
            }
            rest = rest[match.range.upperBound...]
            return true
        }

        private mutating func add(_ character: Character, isLiteral: Bool = true) {
            var current = word ?? Word()
            current.text.append(character)
            current.isLiteral = current.isLiteral && isLiteral
            word = current
        }

        private mutating func endWord() {
            if let word { words.append(word) }
            word = nil
        }

        private mutating func endCommand() {
            endWord()
            if !words.isEmpty { commands.append(words) }
            words = []
        }
    }
}
