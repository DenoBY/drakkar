// Checks every target's imports: a module of this package or of its dependencies only as a direct dependency the
// manifest declares (the compiler's --explicit-target-dependency-import-check passes one that comes through another
// dependency), and, for each target under Sources, only the modules the «Импорт» column of the module table in
// .claude/skills/architecture/SKILL.md allows. Prints one line per violation and fails if there is any.
// .claude is not in git: under CI (GitHub's runners, the checkout copy of Scripts/check_shared_linux.sh) a checkout
// without it gets the manifest check alone; anywhere else it fails.
// Run: swift Scripts/check_imports.swift

import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let skill = root.appendingPathComponent(".claude/skills/architecture/SKILL.md")
let declaredOnly =
    !FileManager.default.fileExists(atPath: skill.path) && ProcessInfo.processInfo.environment["CI"] != nil

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✘ \(message)\n".utf8))
    exit(1)
}

struct Target {
    let name: String
    let path: String
    let dependencies: Set<String>
}

func describePackage() -> [Target] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swift", "package", "describe", "--type", "json"]
    process.currentDirectoryURL = root
    let output = Pipe()
    process.standardOutput = output
    do { try process.run() } catch { fail("Cannot run swift package describe: \(error)") }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0,
        let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let targets = package["targets"] as? [[String: Any]]
    else { fail("swift package describe failed") }
    return targets.compactMap { target in
        guard let name = target["name"] as? String, let path = target["path"] as? String,
            let type = target["type"] as? String, type != "binary"
        else { return nil }
        let dependencies =
            (target["target_dependencies"] as? [String] ?? []) + (target["product_dependencies"] as? [String] ?? [])
        return Target(name: name, path: path, dependencies: Set(dependencies))
    }
}

func subfolders(_ path: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)) ?? []
}

func swiftFiles(in path: String) -> [String] {
    guard let walker = FileManager.default.enumerator(atPath: root.appendingPathComponent(path).path) else { return [] }
    return walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted().map { "\(path)/\($0)" }
}

let importLine = try Regex(
    #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+"#
        + #"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)"#
)

let tripleQuote = String(repeating: "\"", count: 3)

var importsByFile: [String: [String]] = [:]

/// The modules a file imports, inside `#if` too; lines of multi-line string literals (scripts in Swift) are skipped.
func imports(of file: String) -> [String] {
    if let known = importsByFile[file] { return known }
    guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else { return [] }
    var inLiteral = false
    var modules: [String] = []
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if !inLiteral, line.contains("import "), let match = try? importLine.prefixMatch(in: line),
            let module = match.output[1].substring
        {
            modules.append(String(module))
        }
        if line.contains(tripleQuote), line.ranges(of: tripleQuote).count % 2 == 1 { inLiteral.toggle() }
    }
    importsByFile[file] = modules
    return modules
}

/// What a row of the module table allows: names, prefixes for `Name*`, or everything for «всё».
struct Allowed {
    var names: Set<String> = []
    var prefixes: [String] = []
    var everything = false

    func contains(_ module: String) -> Bool {
        everything || names.contains(module) || prefixes.contains { module.hasPrefix($0) }
    }
}

let aliases: [String: [String]] = [
    "FE": ["FoundationEssentials", "Foundation"],
    "libc": ["Darwin", "Glibc", "Musl"],
]

func moduleTable(packageModules: Set<String>) -> [String: Allowed] {
    guard let text = try? String(contentsOf: skill, encoding: .utf8) else {
        fail("No \(skill.path), whose module table lists what each module may import: .claude is the main checkout's")
    }
    let lines = text.split(separator: "\n").map(String.init)
    guard let header = lines.firstIndex(where: { $0.hasPrefix("| Модуль |") }) else {
        fail("No module table («| Модуль |») in \(skill.path)")
    }
    var table: [String: Allowed] = [:]
    for line in lines[(header + 2)...] {
        guard line.hasPrefix("|") else { break }
        let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard cells.count >= 4 else { fail("Bad row of the module table: \(line)") }
        var allowed = Allowed()
        for item in cells[3].split(separator: ",") {
            guard let word = item.split(separator: " ").first else { continue }
            let name = word.replacingOccurrences(of: "`", with: "")
            if name == "всё" {
                allowed.everything = true
            } else if name.hasSuffix("*") {
                allowed.prefixes.append(String(name.dropLast()))
            } else if let expanded = aliases[name] {
                allowed.names.formUnion(expanded)
            } else {
                allowed.names.insert(packageModules.contains("Drakkar" + name) ? "Drakkar" + name : name)
            }
        }
        for module in cells[1].split(separator: ",") {
            table[module.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "`", with: "")] = allowed
        }
    }
    return table
}

let described = describePackage()
// Targets the manifest leaves out on this platform, the Linux host's on macOS: only the table checks them here, and an
// import of one is under an `#if` of the other platform, whose run checks it.
let undescribed = subfolders("Sources").filter { folder in !described.contains { $0.path == "Sources/\(folder)" } }
let checkouts = subfolders(".build/checkouts").flatMap { subfolders(".build/checkouts/\($0)/Sources") }
let packageModules = Set(described.map(\.name) + checkouts + described.flatMap(\.dependencies))
let table = declaredOnly ? [:] : moduleTable(packageModules: packageModules.union(undescribed))
if declaredOnly { print("No \(skill.path) under CI: the manifest's dependencies alone are checked.") }

/// Each violation, by its line, with the files that have it.
var violations: [String: [String]] = [:]
for target in described where !target.path.hasPrefix("ThirdParty/") {
    for file in swiftFiles(in: target.path) {
        for module in imports(of: file) where module != target.name && packageModules.contains(module) {
            if !target.dependencies.contains(module) {
                violations["\(target.name): import \(module) not declared", default: []].append(file)
            }
        }
    }
}
if !declaredOnly {
    let checked =
        described.filter { $0.path.hasPrefix("Sources/") }.map { ($0.name, $0.path) }
        + undescribed.map { ($0, "Sources/\($0)") }
    for (name, path) in checked {
        guard let allowed = table[name] else {
            violations["\(name): no row in the module table of \(skill.path)"] = []
            continue
        }
        for file in swiftFiles(in: path) {
            for module in imports(of: file) where !allowed.contains(module) {
                violations["\(name): import \(module) not allowed", default: []].append(file)
            }
        }
    }
    for name in table.keys.sorted() where !checked.contains(where: { $0.0 == name }) {
        violations["\(name): a row in the module table, but no such target under Sources"] = []
    }
}
for (violation, files) in violations.sorted(by: { $0.key < $1.key }) {
    let more = files.count > 1 ? " and \(files.count - 1) more" : ""
    print("✘ \(violation)" + (files.first.map { " (\($0)\(more))" } ?? ""))
}
exit(violations.isEmpty ? 0 : 1)
