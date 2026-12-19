// Checks every target's imports: a module of this package or of its dependencies only as a direct dependency the
// manifest declares (the compiler's --explicit-target-dependency-import-check passes one that comes through another
// dependency; a product's modules are the ones its package's `swift package describe` lists), and, for each target
// under Sources, only the modules the «Импорт» column of the module table in .claude/skills/architecture/SKILL.md
// allows. Prints one line per violation and fails if there is any.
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
    /// The name its files import it by.
    let module: String
    let path: String
    let targetDependencies: [String]
    let productDependencies: [String]
}

/// What a pipe carried, read to its end on a queue of its own.
final class Drained: @unchecked Sendable {
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        DispatchQueue.global().async {
            self.data = handle.readDataToEndOfFile()
            self.done.signal()
        }
    }

    /// Waits for the pipe's end.
    func all() -> Data {
        done.wait()
        return data
    }
}

/// A run of `swift package describe --type json` on the package in a folder.
struct Description {
    let folder: String
    let process = Process()
    let output = Pipe()
    let errors = Pipe()
    /// Its stderr, read while its stdout is: SwiftPM held on a full stderr would never close its stdout.
    let said: Drained

    /// Starts describing the package in `folder`.
    ///
    /// A dependency's checkout is described with a `scratch` folder of its own, so SwiftPM writes nothing into it.
    init(_ folder: String, scratch: URL? = nil) {
        self.folder = folder
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments =
            ["swift", "package"] + (scratch.map { ["--scratch-path", $0.path] } ?? []) + ["describe", "--type", "json"]
        process.currentDirectoryURL = root.appendingPathComponent(folder)
        process.standardOutput = output
        process.standardError = errors
        said = Drained(errors.fileHandleForReading)
        do { try process.run() } catch { fail("Cannot run swift package describe in \(folder): \(error)") }
    }

    /// The package as SwiftPM describes it; the check fails with SwiftPM's words when it cannot.
    func package() -> [String: Any] {
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let said = self.said.all()
        process.waitUntilExit()
        if process.terminationStatus == 0,
            let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            return package
        }
        let words = (String(bytes: said, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let place = folder.isEmpty ? "the package" : folder
        fail("swift package describe failed in \(place)" + (words.isEmpty ? "" : ":\n\(words)"))
    }
}

/// The module each target of a described package is imported by, by the target's name.
func modules(of package: [String: Any]) -> [String: String] {
    let targets = package["targets"] as? [[String: Any]] ?? []
    return Dictionary(
        targets.compactMap { target in
            guard let name = target["name"] as? String else { return nil }
            return (name, target["c99name"] as? String ?? name)
        },
        uniquingKeysWith: { first, _ in first }
    )
}

func describePackage() -> [Target] {
    let package = Description("").package()
    guard let targets = package["targets"] as? [[String: Any]] else { fail("swift package describe listed no targets") }
    return targets.compactMap { target in
        guard let name = target["name"] as? String, let path = target["path"] as? String,
            let type = target["type"] as? String, type != "binary"
        else { return nil }
        return Target(
            name: name,
            module: target["c99name"] as? String ?? name,
            path: path,
            targetDependencies: target["target_dependencies"] as? [String] ?? [],
            productDependencies: target["product_dependencies"] as? [String] ?? []
        )
    }
}

/// The modules of the dependencies' checkouts: every one, and those each product holds, by the product's name.
func describeCheckouts() -> (all: Set<String>, byProduct: [String: Set<String>]) {
    let folders = subfolders(".build/checkouts").sorted()
    guard !folders.isEmpty else { return ([], [:]) }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("check-imports-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let runs = folders.map { folder in
        Description(".build/checkouts/\(folder)", scratch: scratch.appendingPathComponent(folder))
    }
    var all: Set<String> = []
    var byProduct: [String: Set<String>] = [:]
    for run in runs {
        let package = run.package()
        let module = modules(of: package)
        all.formUnion(module.values)
        for product in package["products"] as? [[String: Any]] ?? [] {
            guard let name = product["name"] as? String else { continue }
            let targets = product["targets"] as? [String] ?? []
            byProduct[name, default: []].formUnion(targets.map { module[$0] ?? $0 })
        }
    }
    return (all, byProduct)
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
let checkouts = describeCheckouts()
let moduleByTarget = Dictionary(described.map { ($0.name, $0.module) }, uniquingKeysWith: { first, _ in first })
// Before the first resolve (a fresh clone, CI) there are no checkouts to tell a product's modules: it is read as one
// module of its own name, as nearly every product is, and said so.
let unresolved = Set(described.flatMap(\.productDependencies)).subtracting(checkouts.byProduct.keys).sorted()
if !unresolved.isEmpty {
    print("No checkout describes \(unresolved.joined(separator: ", ")): each is read as a module of its name.")
}
/// The modules a target may import as its direct dependencies.
func dependencies(of target: Target) -> Set<String> {
    Set(target.targetDependencies.map { moduleByTarget[$0] ?? $0 })
        .union(target.productDependencies.flatMap { checkouts.byProduct[$0] ?? [$0] })
}
let dependenciesByTarget = Dictionary(
    described.map { ($0.name, dependencies(of: $0)) },
    uniquingKeysWith: { first, _ in first }
)
let packageModules = Set(described.map(\.module)).union(checkouts.all).union(dependenciesByTarget.values.joined())
let table = declaredOnly ? [:] : moduleTable(packageModules: packageModules.union(undescribed))
if declaredOnly { print("No \(skill.path) under CI: the manifest's dependencies alone are checked.") }

/// Each violation, by its line, with the files that have it.
var violations: [String: [String]] = [:]
for target in described where !target.path.hasPrefix("ThirdParty/") {
    for file in swiftFiles(in: target.path) {
        for module in imports(of: file) where module != target.module && packageModules.contains(module) {
            if dependenciesByTarget[target.name]?.contains(module) != true {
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
