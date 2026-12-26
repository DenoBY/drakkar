#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Holds the commands of a run to those its automation turned on: Codex has no setting for them, and the sandbox under
/// it only says where they write.
///
/// What it can't read for sure it refuses.
package struct CodexCommandGate: AgentCommandGate, Hashable {
    private static let quietTools: Set<String> = [
        "list_agent_models", "list_mcp_resource_templates", "list_mcp_resources", "message_user", "read_mcp_resource",
        "write_stdin",
    ]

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
        if tool == CodexTools.shell {
            guard let command = call["tool_input"]?["command"]?.stringValue else {
                return "Drakkar could not read this command."
            }
            return refusal(of: command)
        }
        guard CodexTools.title(tool) != nil || Self.quietTools.contains(tool) || tool.hasPrefix("mcp__") else {
            return "Not allowed in this automation: Drakkar does not know the tool \(tool)."
        }
        return nil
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
            return words.count >= start.count
                && zip(words, start).allSatisfy { $0.isLiteral && Array($0.text.utf8) == Array($1.utf8) }
        }
        return isListed || CodexReadingCommands.contain(words)
    }

    /// Codex itself makes a patch written as a command, and the sandbox holds what it writes.
    private static func isPatch(_ command: String) -> Bool {
        guard ShellCommands.hasOnlyPlainBreaks(command) else { return false }
        let lines = command.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(Array.init)
        guard let first = lines.first.map({ String(String.UnicodeScalarView($0)) }),
            let match = first.wholeMatch(of: /apply_patch <<[ \t]?(['"])([A-Za-z_]+)\1/)
        else { return false }
        let end = Array(match.output.2.unicodeScalars)
        guard let ended = lines.dropFirst().firstIndex(of: end) else { return false }
        return lines[(ended + 1)...].allSatisfy(\.isEmpty)
    }
}

/// The commands that only read. `printf` and `test` are none: a shell's own ones set variables and run what an index of
/// an array holds.
private enum CodexReadingCommands {
    private static let any: Set<String> = [
        "basename", "cat", "cmp", "comm", "cut", "date", "df", "diff", "dirname", "du", "echo", "false", "file", "head",
        "jq", "ls", "nl", "paste", "pwd", "realpath", "seq", "shasum", "stat", "tail", "tr", "true", "uname",
        "wc",
        "which",
    ]
    private static func takes(_ name: String, option: String) -> Bool? {
        switch name {
        case "find":
            [
                "-L", "-H", "-E", "-name", "-iname", "-path", "-ipath", "-regex", "-iregex", "-type", "-maxdepth",
                "-mindepth", "-size", "-mtime", "-mmin", "-newer", "-empty", "-prune", "-print", "-print0", "-not",
                "-a",
                "-and", "-o", "-or",
            ].contains(option)
        case "grep", "egrep", "fgrep":
            option.wholeMatch(of: /-[EFGHILRachilnoqrsvwx]*([ABCm][0-9]*|e.*)?/) != nil
                || option.wholeMatch(of: /--(include|exclude|exclude-dir|color)=.*/) != nil
        case "rg":
            option.wholeMatch(of: /-[FHILNSUVchilnosuvw0]*([ABCMm][0-9]*|[egtT].*)?/) != nil
                || option.wholeMatch(
                    of: /--(files|hidden|no-ignore|no-heading|json|(glob|type|sort|max-depth|color)=.*)/
                )
                    != nil
        case "sort": option.wholeMatch(of: /-[Vbdfghnru]*([kt].*)?/) != nil
        default: nil
        }
    }

    static func contain(_ words: [ShellCommands.Word]) -> Bool {
        guard let name = words.first, name.isLiteral else { return false }
        let rest = words.dropFirst()
        if any.contains(name.text) { return true }
        if name.text == "sed" { return isPrinting(rest) }
        if name.text == "uniq" { return hasNoOutputFile(rest) }
        guard takes(name.text, option: "-") != nil else { return false }
        return rest.allSatisfy { word in
            // A pattern of the shell or a variable may stand for any word.
            word.isLiteral && (!word.text.hasPrefix("-") || takes(name.text, option: word.text) == true)
        }
    }

    private static func hasNoOutputFile(_ words: ArraySlice<ShellCommands.Word>) -> Bool {
        words.allSatisfy(\.isLiteral) && words.count { !$0.text.hasPrefix("-") } <= 1
    }

    /// Of `sed` only `sed -n 1,20p`: its scripts write files and start programs.
    private static func isPrinting(_ words: ArraySlice<ShellCommands.Word>) -> Bool {
        guard words.count >= 2, words.allSatisfy(\.isLiteral), words.first?.text == "-n" else { return false }
        let rest = words.dropFirst()
        return rest.first?.text.wholeMatch(of: /([0-9]+(,([0-9]+|\$))?p;?)+/) != nil
            && rest.dropFirst().allSatisfy { !$0.text.hasPrefix("-") }
    }
}

/// The simple commands of a line for `sh`, `bash` or `zsh`.
///
/// Read by scalars, as a shell reads bytes: a `Character` joins a sign with the mark after it, and equals others.
enum ShellCommands {
    struct Word: Hashable, Sendable {
        var text = ""
        /// Whether the shell gives the command this very text.
        var isLiteral = true
    }

    /// Returns the commands of `line` in their order, by their words; `nil` for a line that does more than run them one
    /// after another or through pipes, or that can't be read for sure.
    static func simple(in line: String) -> [[Word]]? {
        guard hasOnlyPlainBreaks(line) else { return nil }
        var reader = Reader(rest: line.unicodeScalars[...])
        return reader.read()
    }

    static func hasOnlyPlainBreaks(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0 == "\n" || $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7F) }
    }

    private struct Reader {
        private static let nameStarts = ScalarSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_"
        )
        var rest: Substring.UnicodeScalarView
        private var commands: [[Word]] = []
        private var words: [Word] = []
        private var word: Word?

        init(rest: Substring.UnicodeScalarView) { self.rest = rest }

        mutating func read() -> [[Word]]? {
            while let next = rest.popFirst() {
                guard take(next) else { return nil }
            }
            endCommand()
            return commands.isEmpty ? nil : commands
        }

        private mutating func take(_ next: Unicode.Scalar) -> Bool {
            switch next {
            case "'": return takeSingleQuoted()
            case "\"": return takeDoubleQuoted()
            case ">": return takeRedirect()
            case "$": return takeVariable()
            case "\\":
                guard let escaped = rest.popFirst(), escaped != "\n", escaped.isASCII else { return false }
                add(escaped)
                return true
            case " ", "\t":
                endWord()
                return true
            case ";", "\n", "|", "&": return takeSeparator(next)
            default: return takePlain(next)
            }
        }

        private mutating func takeSeparator(_ next: Unicode.Scalar) -> Bool {
            let isDoubled = rest.first == next || (next == "|" && rest.first == "&")
            if next == "&", !isDoubled { return false }
            if isDoubled, next == "|" || next == "&" { rest.removeFirst() }
            endCommand()
            return true
        }

        private mutating func takePlain(_ next: Unicode.Scalar) -> Bool {
            guard next.isASCII, !"`()<{}#!^".unicodeScalars.contains(next) else { return false }
            let isPlain = !"*?[]~=".unicodeScalars.contains(next) || (next == "=" && word != nil)
            add(next, isLiteral: isPlain)
            return true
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
                    guard let escaped = rest.popFirst(), escaped != "\n" else { return false }
                    if !"\"\\$`".unicodeScalars.contains(escaped) { add("\\") }
                    add(escaped)
                default: add(next)
                }
            }
            return false
        }

        /// Only `$NAME`: anything else after `$` can run a command or join with what follows.
        private mutating func takeVariable() -> Bool {
            guard let next = rest.first, Self.nameStarts.contains(next) else { return false }
            add("$", isLiteral: false)
            while let next = rest.first, Self.nameStarts.contains(next) || ("0"..."9").contains(next) {
                add(next)
                rest.removeFirst()
            }
            return rest.first != "[" && rest.first != ":"
        }

        /// Only `/dev/null` and the other stream take what a command prints.
        private mutating func takeRedirect() -> Bool {
            if let stream = word, stream.isLiteral, stream.text == "1" || stream.text == "2" { word = nil }
            guard word == nil else { return false }
            for target in [">/dev/null", "> /dev/null", "/dev/null", " /dev/null", "&1", "&2"]
            where rest.starts(with: target.unicodeScalars) {
                let after = rest.dropFirst(target.unicodeScalars.count)
                guard after.first.map({ " \t\n;|&".unicodeScalars.contains($0) }) ?? true else { return false }
                rest = after
                return true
            }
            return false
        }

        private mutating func add(_ scalar: Unicode.Scalar, isLiteral: Bool = true) {
            var current = word ?? Word()
            current.text.unicodeScalars.append(scalar)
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
