#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Tells a shell command that never ends on its own, such as `caffeinate -di` or `tail -f app.log`: nothing wakes the
/// agent that left it running.
///
/// Only a command known to be so counts. One it cannot read, such as a pipe, a loop or a script, may end.
enum EndlessCommand {
    /// Commands that may come before the endless one, over at once.
    private static let quick: Set<String> = ["cd", "echo", "export", "mkdir", "touch"]
    /// Commands that run the command after them in their place.
    private static let wrappers: Set<String> = ["command", "exec", "nohup"]

    static func matches(_ script: String) -> Bool {
        guard let steps = ShellSteps.read(script) else { return false }
        for step in steps {
            let words = step.words.drop { isAssignment($0) || wrappers.contains($0) }
            guard let program = words.first.map(name(of:)) else { continue }
            if !quick.contains(program) { return isEndless(program, Array(words.dropFirst())) }
        }
        return false
    }

    private static func isEndless(_ program: String, _ arguments: [String]) -> Bool {
        switch program {
        case "caffeinate": arguments.allSatisfy(isCaffeinateSwitch)
        case "tail": follows(arguments)
        case "watch": watchesForever(arguments)
        case "sleep": arguments == ["infinity"]
        default: false
        }
    }

    /// `-t` and `-w` set an end, and a command given to `caffeinate` ends it with its own.
    private static func isCaffeinateSwitch(_ word: String) -> Bool {
        word.hasPrefix("-") && word.count > 1 && word.dropFirst().allSatisfy("dimsu".contains)
    }

    private static func follows(_ arguments: [String]) -> Bool {
        var follows = false
        var files = 0
        var rest = arguments[...]
        while let word = rest.popFirst() {
            if word.hasPrefix("--pid") { return false }
            if word == "--follow" || word.hasPrefix("--follow=") {
                follows = true
            } else if word == "--lines" || word == "--bytes" || word == "--sleep-interval" {
                _ = rest.popFirst()
            } else if word.hasPrefix("--") {
                continue
            } else if word.hasPrefix("-"), word.count > 1 {
                let (letters, takesNext) = switches(of: word, withValue: "nbcs")
                if letters.contains(where: "fF".contains) { follows = true }
                if takesNext { _ = rest.popFirst() }
            } else {
                files += 1
            }
        }
        return follows && files > 0
    }

    private static func watchesForever(_ arguments: [String]) -> Bool {
        var rest = arguments[...]
        while let word = rest.popFirst() {
            guard word.hasPrefix("-") else { return true }
            if ["--chgexit", "--errexit", "--equexit"].contains(where: word.hasPrefix) { return false }
            if word == "--interval" {
                _ = rest.popFirst()
            } else if !word.hasPrefix("--") {
                let (letters, takesNext) = switches(of: word, withValue: "nq")
                if letters.contains(where: "geq".contains) { return false }
                if takesNext { _ = rest.popFirst() }
            }
        }
        return false
    }

    /// The letters of the joined switches `word`, up to the first of `withValue`, whose value is the rest of the word
    /// or, when nothing is left of it, the next word.
    private static func switches(of word: String, withValue: String) -> (letters: Substring, takesNext: Bool) {
        let letters = word.dropFirst()
        guard let valued = letters.firstIndex(where: withValue.contains) else { return (letters, false) }
        return (letters[...valued], letters.index(after: valued) == letters.endIndex)
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), let first = word.first, !first.isNumber else { return false }
        return equals != word.startIndex
            && word[..<equals].allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    private static func name(of program: String) -> String {
        program.split(separator: "/").last.map(String.init) ?? program
    }
}
