#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

enum CommandFolders {
    private static let readers: Set<String> = [
        "[", "awk", "basename", "cat", "cmp", "cut", "date", "diff", "dirname", "du", "echo", "exit", "export", "false",
        "file", "find", "for", "grep", "head", "jq", "ls", "nl", "printf", "pwd", "readlink", "realpath", "rg", "sed",
        "sleep", "sort", "stat", "tail", "test", "tree", "true", "uniq", "wc", "which",
    ]
    private static let keywords: Set<String> = ["!", "do", "else", "if", "then", "time", "while"]
    private static let blockEnds: Set<String> = ["done", "esac", "fi"]
    private static let gitChanges: Set<String> = [
        "add", "am", "apply", "checkout", "cherry-pick", "clean", "commit", "merge", "mv", "pull", "rebase", "reset",
        "restore", "revert", "rm", "stash", "switch",
    ]
    private static let gitValued: Set<String> = ["-c", "--git-dir", "--work-tree", "--namespace"]

    static func worked(by command: String, in cwd: URL?) -> [String] {
        var folder = cwd.map { PathKey.withoutPrivate(PathKey.lexical($0)) }
        var entered: String?
        var worked: [String] = []
        for step in ShellSteps.readable(command) {
            worked += step.written.compactMap { file($0, in: folder) }
            let words = step.words.drop { keywords.contains($0) || isAssignment($0) }
            guard let program = words.first?.split(separator: "/").last.map(String.init),
                !blockEnds.contains(program)
            else { continue }
            let arguments = Array(words.dropFirst())
            if program == "cd" || program == "pushd" {
                folder = arguments.first { $0 == "-" || !$0.hasPrefix("-") }.flatMap { path($0, in: folder) }
                entered = folder
                continue
            }
            entered = nil
            if program == "git" {
                worked += git(arguments, in: folder)
            } else if !readers.contains(program) || editsInPlace(program, arguments) {
                worked += [folder].compactMap(\.self)
            }
        }
        worked += [entered].compactMap(\.self)
        return worked.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func file(_ file: String, in folder: String?) -> String? {
        guard let path = path(file, in: folder), !PathKey.isWithin(path, "/dev") else { return nil }
        return PathKey.lexical(path + "/..")
    }

    private static func git(_ arguments: [String], in folder: String?) -> [String] {
        var folder = folder
        var rest = arguments[...]
        while let option = rest.first, option.hasPrefix("-") {
            rest.removeFirst()
            if option == "-C" {
                folder = rest.popFirst().flatMap { path($0, in: folder) }
            } else if gitValued.contains(option) {
                _ = rest.popFirst()
            }
        }
        guard let verb = rest.popFirst() else { return [] }
        if verb == "worktree", rest.popFirst() == "add" {
            return [added(rest).flatMap { path($0, in: folder) }].compactMap(\.self)
        }
        return gitChanges.contains(verb) ? [folder].compactMap(\.self) : []
    }

    private static func added(_ arguments: ArraySlice<String>) -> String? {
        var rest = arguments
        while let word = rest.popFirst() {
            if ["-b", "-B", "--reason"].contains(word) {
                _ = rest.popFirst()
            } else if !word.hasPrefix("-") {
                return word
            }
        }
        return nil
    }

    private static func editsInPlace(_ program: String, _ arguments: [String]) -> Bool {
        program == "sed" && arguments.contains { $0.hasPrefix("-i") || $0 == "--in-place" }
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    private static func path(_ path: String, in folder: String?) -> String? {
        guard !path.isEmpty, path != "-", !path.hasPrefix("~"), !path.contains(where: "$*?`".contains) else {
            return nil
        }
        if path.hasPrefix("/") { return PathKey.withoutPrivate(PathKey.lexical(path)) }
        return folder.map { PathKey.withoutPrivate(PathKey.lexical(PathKey.joined($0, path))) }
    }
}
