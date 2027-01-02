/// The commands of a shell script that run one after another, each as its words without quotes and redirections.
struct ShellSteps {
    struct Step {
        var words: [String] = []
        var written: [String] = []
    }

    private enum Redirection {
        case none, skipped, written
    }

    private var steps: [Step] = []
    private var step = Step()
    private var word: String?
    private var redirection = Redirection.none
    private var goesOnPastPipes = false

    /// - Returns: `nil` for a script with more than plain commands: a pipe, a job in the background, a subshell, a
    ///   substitution or a here-document.
    static func read(_ script: String) -> [Step]? {
        var reader = ShellSteps()
        return reader.takes(script) ? reader.steps : nil
    }

    static func readable(_ script: String) -> [Step] {
        var reader = ShellSteps()
        reader.goesOnPastPipes = true
        if !reader.takes(script) {
            reader.word = nil
            reader.endStep()
        }
        return reader.steps
    }

    static func program(of word: String) -> String {
        word.split(separator: "/").last.map(String.init) ?? word
    }

    static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), let first = word.first, !first.isNumber else { return false }
        return equals != word.startIndex
            && word[..<equals].allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    private mutating func append(_ character: Character) {
        if word == nil { word = "" }
        word?.append(character)
    }

    private mutating func takes(_ script: String) -> Bool {
        var rest = Substring(script)
        while let character = rest.popFirst() {
            switch character {
            case "'", "\"", "\\":
                guard takesQuoted(character, from: &rest) else { return false }
            case "`", "(", ")", "&", "|", "<", ">":
                guard takesOperator(character, from: &rest) else { return false }
            case "#" where word == nil: rest = rest.drop { $0 != "\n" }
            case " ", "\t": endWord()
            case "\n", ";": endStep()
            default: append(character)
            }
        }
        endStep()
        return true
    }

    private mutating func takesQuoted(_ quote: Character, from rest: inout Substring) -> Bool {
        if quote == "\"" { return takesDoubleQuoted(from: &rest) }
        if quote == "\\" {
            guard let next = rest.popFirst() else { return false }
            if next != "\n" { append(next) }
            return true
        }
        guard let end = rest.firstIndex(of: "'") else { return false }
        word = (word ?? "") + rest[..<end]
        rest = rest[rest.index(after: end)...]
        return true
    }

    private mutating func takesOperator(_ sign: Character, from rest: inout Substring) -> Bool {
        switch (sign, rest.first) {
        case ("&", ">"): endWord()
        case ("&", "&"), ("|", "|"):
            rest.removeFirst()
            endStep()
        case ("<", "<"): return false
        case ("<", _), (">", _):
            if word?.allSatisfy(\.isNumber) == true { word = nil }
            endWord()
            let signs = rest.prefix { ">&|".contains($0) }
            rest = rest.dropFirst(signs.count)
            redirection = sign == ">" && !signs.contains("&") ? .written : .skipped
        case ("|", _) where goesOnPastPipes, ("&", _) where goesOnPastPipes: endStep()
        default: return false
        }
        return true
    }

    private mutating func takesDoubleQuoted(from rest: inout Substring) -> Bool {
        var quoted = word ?? ""
        while let character = rest.popFirst() {
            switch character {
            case "\"":
                word = quoted
                return true
            case "`": return false
            case "$" where rest.first == "(": return false
            case "\\":
                guard let next = rest.popFirst() else { return false }
                quoted.append(next)
            default: quoted.append(character)
            }
        }
        return false
    }

    private mutating func endWord() {
        guard let ended = word else { return }
        word = nil
        switch redirection {
        case .none: step.words.append(ended)
        case .written: step.written.append(ended)
        case .skipped: break
        }
        redirection = .none
    }

    private mutating func endStep() {
        endWord()
        redirection = .none
        if !step.words.isEmpty { steps.append(step) }
        step = Step()
    }
}
