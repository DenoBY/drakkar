#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent that needs the user asks of them: a verb and what it is about, such as
/// `Asks to run · swift test`.
package struct AgentAsk: Sendable, Hashable {
    /// What the agent asks for.
    package enum Verb: String, Sendable, Hashable, Codable {
        case answer = "Asks you"
        case run = "Asks to run"
        case edit = "Asks to edit"
        case write = "Asks to write"
        case read = "Asks to read"
        case fetch = "Asks to fetch"
        case search = "Asks to search"
        case use = "Asks to use"
    }

    package var verb: Verb
    /// The question, command, path, address, query or tool, on one line.
    package var subject: String
    /// Questions asked along with the first one.
    package var moreQuestions: Int

    /// The line of an agent that needs the user and does not tell what for.
    package static let waitingLine = "Waiting for your confirmation"
    /// Characters a subject keeps; a longer one is cut at a word.
    package static let subjectLimit = 140

    /// Creates an ask; `subject` is put on one line and cut to `subjectLimit`.
    package init(verb: Verb, subject: String, moreQuestions: Int = 0) {
        self.verb = verb
        self.subject = Self.cut(subject)
        self.moreQuestions = moreQuestions
    }

    /// True when the subject is a command, path, address or tool, set in a monospaced font.
    package var isCode: Bool {
        verb != .answer && verb != .search
    }

    /// `Which database should the tests use? +2`: the subject and how many more questions there are.
    package var summary: String {
        moreQuestions > 0 ? "\(subject) +\(moreQuestions)" : subject
    }

    /// `Asks you · Which database should the tests use? +2`.
    package var line: String {
        "\(verb.rawValue) · \(summary)"
    }

    /// `text` on one line, cut at the last word that fits `subjectLimit`, with `…`.
    static func cut(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > subjectLimit else { return line }
        let head = line.prefix(subjectLimit)
        let words = head.lastIndex(of: " ").map { head[..<$0] } ?? head
        return words.trimming(.whitespaces) + "…"
    }
}

extension AgentAsk {
    /// What an ask is about before it is shown for a workspace: a path or a command is still whole.
    package enum Subject: Sendable, Hashable, Codable {
        /// A question, address, query or tool, shown as it is.
        case text(String)
        /// A file's absolute or relative path.
        case path(String)
        /// A shell command, which may run several lines.
        case command(String)
    }

    /// An ask as the agent's adapter reads it from the agent's event, before it is shown for a workspace.
    package struct Draft: Sendable, Hashable, Codable {
        package var verb: Verb
        package var subject: Subject
        package var moreQuestions: Int

        package init(verb: Verb, subject: Subject, moreQuestions: Int = 0) {
            self.verb = verb
            self.subject = subject
            self.moreQuestions = moreQuestions
        }

        /// The ask as the workspace at `root` shows it.
        ///
        /// - Parameters:
        ///   - root: The workspace's folder: a path in it is shown from it, and `cd <root> &&` before a
        ///     command is left out.
        ///   - home: The home folder's path: a path in it starts with `~`.
        /// - Returns: The verb and its subject on one line.
        package func ask(root: String, home: String) -> AgentAsk {
            let shown =
                switch subject {
                case .text(let text): text
                case .path(let path): AgentAsk.shownPath(path, root: root, home: home)
                case .command(let command): AgentAsk.shownCommand(command, root: root) ?? command
                }
            return AgentAsk(verb: verb, subject: shown, moreQuestions: moreQuestions)
        }
    }

    /// The folders macOS links into `/private`.
    private static let privateLinks = ["/private/var/", "/private/tmp/", "/private/etc/"]

    /// The first line of `command` that runs something, without `cd <root> &&` and variables set
    /// before it; the first line with text when every line only sets variables, `nil` when there is none.
    package static func shownCommand(_ command: String, root: String) -> String? {
        let lines = command.split(whereSeparator: \.isNewline).map { $0.trimming(.whitespaces) }
        guard let first = lines.first(where: { !$0.isEmpty }) else { return nil }
        for line in lines where !line.isEmpty {
            let rest = droppingAssignments(droppingCD(droppingAssignments(line), root: root))
            if !rest.isEmpty { return rest }
        }
        return first
    }

    /// `line` without the variables it sets before its command, such as `S=/tmp/x; ` or
    /// `export A="b c" && `; `FOO=1 make` keeps `FOO=1`, as it is part of the command.
    private static func droppingAssignments(_ line: String) -> String {
        var rest = Substring(line)
        while true {
            var head = rest
            if head.hasPrefix("export ") { head = head.dropFirst(7).drop { $0 == " " } }
            guard let value = assignmentValue(head) else { break }
            var after = value.drop { $0 == " " }
            if after.hasPrefix("&&") {
                after = after.dropFirst(2)
            } else if after.hasPrefix(";") {
                after = after.dropFirst()
            } else if !after.isEmpty {
                break
            }
            rest = after.drop { $0 == " " }
        }
        return String(rest)
    }

    /// What follows `NAME=value` at the start of `text`; `nil` when it does not start with one.
    ///
    /// The value ends at a space, `;` or `&` outside quotes and `$(…)`.
    private static func assignmentValue(_ text: Substring) -> Substring? {
        guard let equals = text.firstIndex(of: "="), equals != text.startIndex,
            let start = text.first, start == "_" || start.isLetter,
            text[..<equals].allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber })
        else { return nil }
        var quote: Character?
        var depth = 0
        var index = text.index(after: equals)
        while index < text.endIndex {
            let character = text[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
            } else if depth == 0, character == " " || character == ";" || character == "&" {
                break
            }
            index = text.index(after: index)
        }
        return quote == nil && depth == 0 ? text[index...] : nil
    }

    /// `line` without a leading `cd <root> &&`, `cd "<root>" &&` or `cd '<root>' &&`.
    private static func droppingCD(_ line: String, root: String) -> String {
        guard line.hasPrefix("cd ") else { return line }
        var rest = Substring(line.dropFirst(3)).drop { $0 == " " }
        let spellings = [root + "/", root].flatMap { [$0, "\"\($0)\"", "'\($0)'"] }
        // `cd /ws-40` is another folder than `/ws-4`.
        guard
            let folder = spellings.first(where: {
                rest.hasPrefix($0) && (rest.dropFirst($0.count).first == " " || rest.dropFirst($0.count).first == "&")
            })
        else { return line }
        rest = rest.dropFirst(folder.count)
        rest = rest.drop { $0 == " " }
        guard rest.hasPrefix("&&") else { return line }
        return String(rest.dropFirst(2).drop { $0 == " " })
    }

    /// `daemon/conn.py` for a file in `root`, `~/.ssh/config` for one in `home`, other paths whole.
    ///
    /// Read from the text alone: `..` and `.` are taken out, and `/private` before the folders macOS
    /// links into it, as `root` and `home` come without it.
    package static func shownPath(_ path: String, root: String, home: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var standard = URL(filePath: path).standardized.path(percentEncoded: false)
        if privateLinks.contains(where: { standard.hasPrefix($0) }) { standard.removeFirst("/private".count) }
        if standard.hasPrefix(root + "/") { return String(standard.dropFirst(root.count + 1)) }
        if standard == home { return "~" }
        if standard.hasPrefix(home + "/") { return "~" + standard.dropFirst(home.count) }
        return standard
    }
}
