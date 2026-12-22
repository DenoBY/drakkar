// Checks that no type under Sources holds more than 3000 lines of code with all its extensions: the signal to split
// a type (.claude/skills/architecture/SKILL.md), which file and type body lengths miss once a type is spread over
// files of extensions. A line of code is one that is neither blank nor a comment alone; a top-level type or extension
// counts from its first line to its closing brace. Scenarios and harnesses are tests and long by their steps.
// Run: swift Scripts/check_type_lengths.swift

import Foundation

let limit = 3000
/// Types still to be split; a split type leaves the list, or the check fails.
let notYetSplit: Set<String> = ["HostEngine"]
let skipped = ["Sources/Drakkar/Debug/"]

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

let modifier =
    #"(?:@[\w.]+(?:\([^)]*\))?|public|private|fileprivate|internal|package|open|final|nonisolated|indirect"#
    + #"|distributed)(?:\([\w ]+\))?"#
let typeLine = try! NSRegularExpression(
    pattern: #"^(?:"# + modifier + #"\s+)*(?:class|struct|actor|enum|extension)\s+([\w.]+)"#
)

/// Whether `line` is code: neither blank nor a comment alone.
func isCode(_ line: String) -> Bool {
    let text = line.trimmingCharacters(in: .whitespaces)
    return !text.isEmpty && !text.hasPrefix("//") && !text.hasPrefix("/*") && !text.hasPrefix("*")
}

/// The lines of code of each top-level type and extension of the file, by the type's name.
func lengths(in file: URL) -> [String: Int] {
    guard let source = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
    let lines = source.components(separatedBy: "\n")
    var found: [String: Int] = [:]
    var index = 0
    while index < lines.count {
        let line = lines[index]
        guard let match = typeLine.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
            let range = Range(match.range(at: 1), in: line)
        else {
            index += 1
            continue
        }
        let name = String(line[range])
        var end = index
        let endsOnItsLine = line.hasSuffix("{}") || line.hasSuffix("}")
        while !endsOnItsLine, end < lines.count, !lines[end].hasPrefix("}") { end += 1 }
        found[name, default: 0] += lines[index...min(end, lines.count - 1)].filter(isCode).count
        index = end + 1
    }
    return found
}

let sources = root.appendingPathComponent("Sources")
let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects ?? [])
    .compactMap { $0 as? URL }
    .filter { $0.pathExtension == "swift" }
    .filter { file in !skipped.contains { file.path.hasPrefix(root.appendingPathComponent($0).path) } }
var totals: [String: Int] = [:]
for file in files {
    for (name, count) in lengths(in: file) { totals[name, default: 0] += count }
}

var problems: [String] = []
for (name, count) in totals where count > limit && !notYetSplit.contains(name) {
    problems.append(
        "\(name) holds \(count) lines of code with its extensions, more than \(limit): "
            + "move a part with its own state or a scenario of several parts into a type of its own"
    )
}
for name in notYetSplit.sorted() where (totals[name] ?? 0) <= limit {
    problems.append("\(name) holds \(limit) lines of code or fewer: take it out of notYetSplit in this script")
}
for problem in problems.sorted() {
    FileHandle.standardError.write(Data("✘ \(problem)\n".utf8))
}
exit(problems.isEmpty ? 0 : 1)
