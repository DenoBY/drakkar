package enum WorktreeAddCommand: String, Sendable, Hashable, Codable {
    case started
    case ended

    package static func matches(_ command: String) -> Bool {
        let words = command.split(whereSeparator: \.isWhitespace)
        return zip(words, words.dropFirst()).contains { $0 == "worktree" && $1 == "add" }
    }
}
