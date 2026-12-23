import DrakkarModel
import Foundation

/// Code a question is about: lines of a file with their text, or a whole file.
package struct AskCode: Hashable, Sendable {
    /// The file's path from the copy's root.
    package var path: String
    /// The first and last line, counted from 1; `nil` for the whole file.
    package var lines: ClosedRange<Int>?
    /// The text of ``lines``; empty for a whole file.
    package var text: String

    package init(path: String, lines: ClosedRange<Int>? = nil, text: String = "") {
        self.path = path
        self.lines = lines
        self.text = text
    }

    /// The code of `lines`, counted from 1, of a file whose text is `text`.
    init(path: String, lines: ClosedRange<Int>, of text: String) {
        let utf8 = text.utf8
        let newline = UInt8(ascii: "\n")
        var line = 1
        var start: String.Index? = lines.lowerBound == 1 ? utf8.startIndex : nil
        var end = utf8.endIndex
        var index = utf8.startIndex
        while index < utf8.endIndex {
            if utf8[index] == newline {
                if line == lines.upperBound {
                    end = index
                    break
                }
                line += 1
                if line == lines.lowerBound { start = utf8.index(after: index) }
            }
            index = utf8.index(after: index)
        }
        self.init(path: path, lines: lines, text: start.map { String(text[$0..<end]) } ?? "")
    }

    /// The chip the question keeps of it.
    package var chip: AskChip {
        AskChip(path: path, lines: lines)
    }

    /// The question as the agent reads it: where the code is and its lines, then what the user typed.
    ///
    /// `conn.py:43-44` and the lines fenced, `About file conn.py`, or the question alone for the project.
    static func prompt(_ question: String, about code: AskCode?) -> String {
        guard let code else { return question }
        guard let lines = code.lines else { return "About file \(code.path)\n\n\(question)" }
        let range = lines.count == 1 ? "\(lines.lowerBound)" : "\(lines.lowerBound)-\(lines.upperBound)"
        let place = "\(code.path):\(range)"
        guard !code.text.isEmpty else { return "\(place)\n\n\(question)" }
        let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: code.text) + 1))
        let text = code.text.hasSuffix("\n") ? String(code.text.dropLast()) : code.text
        return "\(place)\n\(fence)\n\(text)\n\(fence)\n\n\(question)"
    }

    /// The longest run of backticks in `text`: the fence around it must be longer.
    private static func longestBacktickRun(in text: String) -> Int {
        var (longest, run) = (0, 0)
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }
}

/// How the answer to the last question of a conversation goes.
package enum AskAnswerState: Hashable, Sendable {
    case running
    case done
    /// The agent failed: why, in words for the person, and what its program printed besides the answer.
    case failed(reason: String, output: String)
    /// The agent's program is not on the copy's machine.
    case programNotFound(reason: String)

    /// Whether Ask again may send the question once more.
    package var canAskAgain: Bool {
        switch self {
        case .failed, .programNotFound: true
        case .running, .done: false
        }
    }

    init(_ failure: AskFailure) {
        switch failure {
        case .failed(let reason, let output): self = .failed(reason: reason, output: output)
        case .programNotFound(let reason): self = .programNotFound(reason: reason)
        }
    }

    /// The failure a conversation keeps of this answer; `nil` unless it failed.
    var failure: AskFailure? {
        switch self {
        case .failed(let reason, let output): .failed(reason: reason, output: output)
        case .programNotFound(let reason): .programNotFound(reason: reason)
        case .running, .done: nil
        }
    }
}

package enum AskActivity: Hashable, Sendable {
    case thinking
    case readingFiles
}

/// The text of an answer as its lines come: whole messages, then the pieces of the one under way.
struct AskAnswerText {
    private var whole: [String] = []
    private var pieces = ""

    var text: String {
        (whole + [pieces]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    mutating func add(piece: String) {
        pieces += piece
    }

    /// Takes a whole message in place of the pieces since the one before it.
    mutating func add(message: String) {
        whole.append(message)
        pieces = ""
    }
}

extension DiffExcerpt {
    /// The code Ask takes of the rows: the new-file lines they stand for and the code they read there.
    package func askCode(newFileLines: [String]?) -> AskCode {
        AskCode(path: path, lines: lines, text: code(newFileLines: newFileLines))
    }
}
