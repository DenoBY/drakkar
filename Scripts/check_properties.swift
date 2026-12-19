// Checks that no class, struct or actor under Sources holds more than 40 stored properties: the signal to split a
// type (.claude/skills/architecture/SKILL.md). A stored property is a `let` or a `var` without a getter at the
// member level of the type's body, inside `#if` too; a static one is not the instance's. Extensions hold none.
// Run: swift Scripts/check_properties.swift

import Foundation

let limit = 40
/// Types still to be split; a split type leaves the list, or the check fails.
let notYetSplit: Set<String> = [
    "AppStore", "ConnectionAddBody", "DiffView", "EditorDocument", "GitLogPanel", "HostEngine", "MenuItem",
    "NewWorkspaceBody", "PaneModel", "ReviewStore", "ServerMachines", "WorkspaceModel",
]

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

let modifier =
    #"(?:@[\w.]+(?:\([^)]*\))?|public|private|fileprivate|internal|package|open|final|nonisolated|indirect"#
    + #"|distributed|lazy|weak|unowned|override|dynamic|required)(?:\([\w ]+\))?"#
let typeLine = try! NSRegularExpression(
    pattern: #"^( *)(?:"# + modifier + #"\s+)*(?:class|struct|actor)\s+(\w+)"#
)
let propertyLine = try! NSRegularExpression(pattern: #"^(?:"# + modifier + #"\s+)*(?:let|var)\s"#)
let notTypes: Set<String> = ["var", "let", "func", "subscript", "init"]

func matches(_ regex: NSRegularExpression, _ line: String) -> NSTextCheckingResult? {
    regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
}

func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }

/// Whether the member line `line`, the `index`th of `lines`, declares a stored property.
func isStored(_ line: String, at index: Int, of lines: [String]) -> Bool {
    let text = trimmed(line)
    guard matches(propertyLine, text) != nil, !text.contains("static ") else { return false }
    guard let brace = text.firstIndex(of: "{") else { return true }
    if text[..<brace].contains("=") { return true }
    let rest = trimmed(String(text[text.index(after: brace)...]))
    let next = lines[(index + 1)...].lazy.map(trimmed).first { !$0.isEmpty && !$0.hasPrefix("//") }
    let observer = rest.isEmpty ? next ?? "" : rest
    return observer.hasPrefix("didSet") || observer.hasPrefix("willSet")
}

struct Found {
    let name: String
    let place: String
    let count: Int
}

/// Every class, struct and actor of the file with its stored properties.
func types(in file: URL) -> [Found] {
    guard let source = try? String(contentsOf: file, encoding: .utf8) else { return [] }
    let lines = source.components(separatedBy: "\n")
    let path = String(file.path.dropFirst(root.path.count + 1))
    var found: [Found] = []
    for (start, line) in lines.enumerated() {
        guard let match = matches(typeLine, line), let range = Range(match.range(at: 2), in: line) else { continue }
        let name = String(line[range])
        guard !notTypes.contains(name) else { continue }
        let outer = indent(line)
        guard let open = lines[start...].firstIndex(where: { trimmed($0).hasSuffix("{") }) else { continue }
        var count = 0
        var conditions = 0
        for index in (open + 1)..<lines.count {
            let member = lines[index]
            let text = trimmed(member)
            if text.isEmpty { continue }
            if indent(member) == outer, text.hasPrefix("}") { break }
            let level = outer + 4 * (conditions + 1)
            if text.hasPrefix("#if"), indent(member) == level {
                conditions += 1
            } else if text.hasPrefix("#endif"), indent(member) == level - 4, conditions > 0 {
                conditions -= 1
            } else if indent(member) == level, isStored(member, at: index, of: lines) {
                count += 1
            }
        }
        found.append(Found(name: name, place: "\(path):\(start + 1)", count: count))
    }
    return found
}

let sources = root.appendingPathComponent("Sources")
let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects ?? [])
    .compactMap { $0 as? URL }
    .filter { $0.pathExtension == "swift" }
let all = files.flatMap(types(in:))

var problems: [String] = []
for type in all where type.count > limit && !notYetSplit.contains(type.name) {
    problems.append(
        "\(type.place): \(type.name) holds \(type.count) stored properties, more than \(limit): "
            + "move a part with its own state into a type it owns"
    )
}
for name in notYetSplit.sorted() where !all.contains(where: { $0.name == name && $0.count > limit }) {
    problems.append("\(name) holds \(limit) stored properties or fewer: take it out of notYetSplit in this script")
}
for problem in problems.sorted() {
    FileHandle.standardError.write(Data("✘ \(problem)\n".utf8))
}
exit(problems.isEmpty ? 0 : 1)
