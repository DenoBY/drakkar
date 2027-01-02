#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

enum CommandFolders {
    private static let readers: Set<String> = [
        "[", "ag", "alias", "awk", "basename", "bat", "break", "case", "cat", "cksum", "cmp", "column", "comm",
        "continue", "curl", "cut", "date", "declare", "df", "diff", "dig", "dirname", "du", "echo", "egrep", "exit",
        "export", "expr", "false", "fd", "fgrep", "file", "find", "fold", "for", "gh", "grep", "head", "hexdump",
        "hostname", "id", "jq", "kill", "less", "let", "local", "ls", "lsof", "man", "md5", "md5sum", "mdfind", "more",
        "nl", "nm", "od", "otool", "paste", "pgrep", "pkill", "printenv", "printf", "ps", "pwd", "read", "readlink",
        "realpath", "return", "rev", "rg", "sed", "seq", "set", "sha1sum", "sha256sum", "shasum", "shift", "sleep",
        "sort", "stat", "strings", "sw_vers", "sysctl", "tac", "tail", "test", "top", "tr", "trap", "tree", "true",
        "type", "uname", "uniq", "unset", "uptime", "wait", "wc", "which", "whoami", "xxd", "yes", "yq",
    ]
    private static let keywords: Set<String> = ["!", "do", "elif", "else", "if", "then", "time", "until", "while", "{"]
    private static let blockEnds: Set<String> = ["done", "esac", "fi", "}"]
    private static let carriers: [String: Set<String>] = [
        "command": [], "env": ["-u"], "exec": ["-a"], "nice": ["-n"], "nohup": [], "sudo": ["-u"],
        "timeout": ["-k", "-s"], "xargs": ["-E", "-I", "-J", "-L", "-P", "-R", "-d", "-n", "-s"],
    ]
    private static let gitChanges: Set<String> = [
        "add", "am", "apply", "checkout", "cherry-pick", "clean", "commit", "merge", "mv", "pull", "rebase", "reset",
        "restore", "revert", "rm", "stash", "switch",
    ]
    private static let gitValued: Set<String> = ["-c", "--git-dir", "--work-tree", "--namespace"]

    static func worked(by command: String, in cwd: URL?) -> [String] {
        var folder = cwd.map { PathKey.withoutPrivate(PathKey.lexical($0)) }
        var left: [String?] = []
        var entered: String?
        var worked: [String] = []
        var isTesting = false
        for step in ShellSteps.readable(command) {
            isTesting = (isTesting || step.words.contains("[[")) && !step.words.contains("]]")
            worked += step.written.compactMap { file($0, in: folder) }
            let words = Array(step.words.drop { keywords.contains($0) || ShellSteps.isAssignment($0) })
            if isTesting || words.contains("]]") {
                entered = nil
                continue
            }
            guard let program = words.first.map(ShellSteps.program), !blockEnds.contains(program) else { continue }
            switch program {
            case "cd", "pushd":
                if program == "pushd" { left.append(folder) }
                folder = words.dropFirst().first { $0 == "-" || !$0.hasPrefix("-") }.flatMap { path($0, in: folder) }
                entered = folder
            case "popd":
                folder = left.popLast() ?? nil
                entered = nil
            default:
                worked += folders(words, in: folder)
                entered = nil
            }
        }
        worked += [entered].compactMap(\.self)
        return worked.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static func folders(_ words: [String], in folder: String?) -> [String] {
        let words = carried(words)
        guard let program = words.first.map(ShellSteps.program) else { return [] }
        if program == "git" { return git(Array(words.dropFirst()), in: folder) }
        return readers.contains(program) && !editsInPlace(program, words) ? [] : [folder].compactMap(\.self)
    }

    private static func carried(_ words: [String]) -> [String] {
        var rest = words[...]
        while let carrier = rest.first.map(ShellSteps.program), let valued = carriers[carrier] {
            rest.removeFirst()
            while let option = rest.first, option.hasPrefix("-") || ShellSteps.isAssignment(option) {
                if carrier == "command", option.lowercased() == "-v" { return [] }
                rest.removeFirst()
                if valued.contains(option) { _ = rest.popFirst() }
            }
            if carrier == "timeout" { _ = rest.popFirst() }
        }
        return Array(rest)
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

    private static func path(_ path: String, in folder: String?) -> String? {
        guard !path.isEmpty, path != "-", !path.hasPrefix("~"), !path.contains(where: "$*?`".contains) else {
            return nil
        }
        if path.hasPrefix("/") { return PathKey.withoutPrivate(PathKey.lexical(path)) }
        return folder.map { PathKey.withoutPrivate(PathKey.lexical(PathKey.joined($0, path))) }
    }
}
