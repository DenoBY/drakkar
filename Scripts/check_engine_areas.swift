import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let engineType = "HostEngine"
let inheritableByAreas: Set<String> = ["Actor", "AreaEngine", "ToolProjectEngine"]

struct Block {
    let kind: String
    let name: String
    let inherited: [String]
    let place: String
    let body: [String]
}

func groups(_ pattern: String, in text: String) -> [[String]] {
    let expression = try! NSRegularExpression(pattern: pattern)
    return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
        (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
}

func withoutComment(_ line: String) -> String {
    line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
}

func blocks(in file: URL) -> [Block] {
    guard let source = try? String(contentsOf: file, encoding: .utf8) else { return [] }
    let lines = source.components(separatedBy: "\n").map(withoutComment)
    let path = String(file.path.dropFirst(root.path.count + 1))
    return lines.indices.compactMap { start in
        let head = #"^(?:[\w@]+(?:\(\w+\))? +)*(class|struct|actor|enum|extension|protocol) +(\w+)(?: *: *([^{]*))?"#
        guard let found = groups(head, in: lines[start]).first else { return nil }
        let endsOnItsLine = lines[start].hasSuffix("}")
        let end = endsOnItsLine ? start : lines[start...].firstIndex { $0.hasPrefix("}") } ?? start
        return Block(
            kind: found[0],
            name: found[1],
            inherited: groups(#"(\w+)"#, in: found[2]).map { $0[0] },
            place: "\(path):\(start + 1)",
            body: Array(lines[start...end])
        )
    }
}

let sources = root.appendingPathComponent("Sources/DrakkarHost")
let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects ?? [])
    .compactMap { $0 as? URL }
    .filter { $0.pathExtension == "swift" }
let all = files.sorted { $0.path < $1.path }.flatMap(blocks(in:))
let declared = Set(all.filter { !["extension", "protocol"].contains($0.kind) }.map(\.name))

var protocolsTakenAsEngine: [String: Set<String>] = [:]
var storedTypes: [String: Set<String>] = [:]
for block in all where block.kind != "protocol" {
    let text = block.body.joined(separator: "\n")
    protocolsTakenAsEngine[block.name, default: []].formUnion(
        groups(#"\bisolated some (\w+Engine)\b"#, in: text).map { $0[0] }
    )
    for line in block.body {
        let member = #"^ {4}(?:[\w@]+(?:\(\w+\))? +)*(?:let|var) +\w+(?: *: *([^={]+)| *= *(\w+)\()"#
        guard let type = groups(member, in: line).first?.joined(separator: " ") else { continue }
        storedTypes[block.name, default: []].formUnion(groups(#"(\w+)"#, in: type).map { $0[0] })
    }
}

func isArea(_ type: String) -> Bool { protocolsTakenAsEngine[type]?.isEmpty == false }

var protocolsThatMayName: [String: Set<String>] = [:]
for part in (storedTypes[engineType] ?? []).intersection(declared) {
    if isArea(part) {
        protocolsThatMayName[part] = protocolsTakenAsEngine[part]
        continue
    }
    let held = (storedTypes[part] ?? []).intersection(declared)
    guard held.contains(where: isArea) else { continue }
    for area in held { protocolsThatMayName[area] = protocolsTakenAsEngine[area] ?? [] }
    let own = held.map { protocolsTakenAsEngine[$0] ?? [] }
    protocolsThatMayName[part] = own.dropFirst().reduce(own[0]) { $0.intersection($1) }
}

var problems: [String] = []
if protocolsThatMayName.isEmpty {
    problems.append("\(engineType) holds no area: this script no longer reads its parts")
}
for (area, engines) in protocolsThatMayName where engines.count > 1 && isArea(area) {
    problems.append("\(area) takes the engine by \(engines.sorted().joined(separator: ", ")): an area has one protocol")
}
for block in all where block.kind == "protocol" && block.name.hasSuffix("Engine") {
    for parent in block.inherited where parent.hasSuffix("Engine") && !inheritableByAreas.contains(parent) {
        problems.append("\(block.place): \(block.name) inherits \(parent) with all that area sees")
    }
    let named = Set(groups(#"\b(\w+)\b(?!\.)"#, in: block.body.dropFirst().joined(separator: "\n")).map { $0[0] })
    for area in named where protocolsThatMayName[area]?.contains(block.name) == false {
        problems.append(
            "\(block.place): \(block.name) hands out \(area) whole: name the calls it makes to it, HostEngine forwards them"
        )
    }
}
for problem in problems.sorted() {
    FileHandle.standardError.write(Data("✘ \(problem)\n".utf8))
}
exit(problems.isEmpty ? 0 : 1)
