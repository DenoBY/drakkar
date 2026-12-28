/// A shell line an agent ran.
package enum ShellLine {
    /// The line the user would type for a command recorded as its shell got it: `git status` for
    /// `/bin/zsh -lc 'git status'`; any other command as it is.
    package static func inner(of command: String) -> String {
        guard let match = command.prefixMatch(of: #/\S*sh -l?c /#) else { return command }
        return unquoted(command[match.range.upperBound...]) ?? command
    }

    /// The word `text` spells for a shell, `nil` when it is more than one or its quotes do not close.
    private static func unquoted(_ text: Substring) -> String? {
        var word = ""
        var quote: Quote?
        var rest = text
        while let character = rest.popFirst() {
            if character == quote?.closing {
                quote = nil
            } else if character == "\\", quote != .single {
                guard let escaped = rest.popFirst() else { return nil }
                if quote == .double, !"\"\\$`".contains(escaped) { word.append(character) }
                word.append(escaped)
            } else if quote == nil, let opened = Quote(opening: character, next: nil) {
                quote = opened
            } else if quote == nil, character.isWhitespace {
                return nil
            } else {
                word.append(character)
            }
        }
        return quote == nil ? word : nil
    }

    /// `command` without the `cd …` it starts with: moving says nothing about the work.
    package static func withoutMove(_ command: String) -> String {
        let move = #/\s*cd\s+(?:'[^']*'|"[^"]*"|[^\s;&|'"]+)\s*(?:;|&&|\n)\s*/#
        guard let match = command.prefixMatch(of: move), match.range.upperBound < command.endIndex else {
            return command
        }
        return String(command[match.range.upperBound...])
    }

    private static let programCategories: [String: ToolCategory] = [
        "grep": .search, "rg": .search, "ag": .search, "ack": .search, "find": .search, "fd": .search,
        "ls": .list, "tree": .list,
    ]

    /// Programs that only shape what a search or a listing piped into them prints.
    private static let pipeFilters: Set<String> = ["head", "tail", "sort", "uniq", "wc", "cut", "tr", "column", "nl"]

    /// Options of a search program that run commands, delete what it finds or write files.
    private static let runningOptions: [String: Set<String>] = [
        "find": ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"],
        "fd": ["-x", "--exec", "-X", "--exec-batch"],
        "rg": ["--pre"],
    ]

    /// The category of a shell command by the programs it runs: `ls` lists, `grep` searches.
    ///
    /// Every command of the line has to search or list for the call to fold: `ls && rm -rf build`
    /// is a command, as the `rm` would hide in the fold otherwise. So is a line that writes a file
    /// or runs a command substitution. A search piped into `head` or `sort` is still a search.
    static func category(of command: String) -> ToolCategory {
        guard let parts = commands(of: command) else { return .command }
        var category: ToolCategory?
        for (part, isPiped) in parts {
            let words = part.split(whereSeparator: \.isWhitespace)
            // `VAR=1 grep …`: the assignment is not the program.
            guard
                let index = words.firstIndex(where: {
                    $0.split(separator: "/", omittingEmptySubsequences: false).first?.contains("=") != true
                })
            else { continue }
            let word = words[index]
            let program = String(word.split(separator: "/").last ?? word)
            // `cd dir && grep …`: moving says nothing about the work.
            if program == "cd" { continue }
            if isPiped, pipeFilters.contains(program) { continue }
            guard let found = programCategories[program] else { return .command }
            if let options = runningOptions[program], words[index...].contains(where: { isOption($0, in: options) }) {
                return .command
            }
            category = category ?? found
        }
        return category ?? .command
    }

    /// True for `--pre` and `--pre=cmd` alike.
    private static func isOption(_ word: Substring, in options: Set<String>) -> Bool {
        options.contains(String(word.prefix { $0 != "=" }))
    }

    /// The quoting in force at a point of a shell line.
    private enum Quote {
        case single
        case double
        /// `$'…'`, where a backslash escapes the next character, a quote too.
        case ansiC

        /// The quote that `character`, followed by `next`, opens outside quotes.
        init?(opening character: Character, next: Character?) {
            switch character {
            case "'": self = .single
            case "\"": self = .double
            case "$" where next == "'": self = .ansiC
            default: return nil
            }
        }

        var openingLength: Int { self == .ansiC ? 2 : 1 }
        var hasEscapes: Bool { self != .single }
        var closing: Character { self == .double ? "\"" : "'" }
    }

    /// True for the start of a command substitution, `` `…` `` or `$(…)`.
    private static func substitutes(_ character: Character, next: Character?) -> Bool {
        character == "`" || (character == "$" && next == "(")
    }

    /// The simple commands of a shell line, each with whether its input is piped from the one before.
    ///
    /// Splits on `;`, `&&`, `||`, `|`, `&` and new lines outside quotes; `2>&1` and `&>` stay
    /// redirections. `nil` when the line runs or writes more than its commands show: a command
    /// substitution, a process substitution or a redirection to a file other than `/dev/null`.
    private static func commands(of line: String) -> [(text: Substring, isPiped: Bool)]? {
        var parts: [(Substring, Bool)] = []
        var quote: Quote?
        var start = line.startIndex
        var isPiped = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            let next = line[line.index(after: index)...].first
            if let open = quote {
                if character == "\\", open.hasEscapes {
                    index = line.index(index, offsetBy: 2, limitedBy: line.endIndex) ?? line.endIndex
                    continue
                }
                if character == open.closing {
                    quote = nil
                } else if open == .double, substitutes(character, next: next) {
                    return nil
                }
            } else if let opened = Quote(opening: character, next: next) {
                quote = opened
                index = line.index(index, offsetBy: opened.openingLength)
                continue
            } else if character == "\\" {
                index = line.index(index, offsetBy: 2, limitedBy: line.endIndex) ?? line.endIndex
                continue
            } else if substitutes(character, next: next) || writes(at: index, in: line) {
                return nil
            } else if let (length, pipes) = separator(at: index, in: line) {
                parts.append((line[start..<index], isPiped))
                isPiped = pipes
                index = line.index(index, offsetBy: length)
                start = index
                continue
            }
            index = line.index(after: index)
        }
        parts.append((line[start...], isPiped))
        return parts
    }

    /// True when the unquoted character at `index` starts a redirection to a file other than
    /// `/dev/null`, or a process substitution.
    ///
    /// `>&2` and `2>&1` only point one stream at another; `<` reads, and `<(…)` runs a command.
    private static func writes(at index: String.Index, in line: String) -> Bool {
        let character = line[index]
        var target = line.index(after: index)
        if character == "<" { return line[target...].first == "(" }
        guard character == ">", index == line.startIndex || line[line.index(before: index)] != ">" else {
            return false
        }
        while let next = line[target...].first, next == ">" || next == "|" {
            target = line.index(after: target)
        }
        if line[target...].first == "&" {
            target = line.index(after: target)
            if let next = line[target...].first, next.isNumber || next == "-" { return false }
        }
        let file = line[target...].drop { $0 == " " || $0 == "\t" }
            .prefix { !$0.isWhitespace && !";|&<>()".contains($0) }
        return file != "/dev/null"
    }

    /// The control operator at `index`: its length, and whether it pipes into the next command.
    private static func separator(at index: String.Index, in line: String) -> (length: Int, pipes: Bool)? {
        let following = line[line.index(after: index)...].first
        switch line[index] {
        case ";", "\n":
            return (1, false)
        case "|":
            return following == "|" ? (2, false) : (1, true)
        case "&":
            let previous = index > line.startIndex ? line[line.index(before: index)] : nil
            if previous == ">" || previous == "<" || following == ">" { return nil }
            return following == "&" ? (2, false) : (1, false)
        default:
            return nil
        }
    }
}
