#if DEBUG
import Foundation

/// The part of the app a scenario checks: `Scripts/scenarios.sh --block <name>` runs a block, and every
/// run ends with a line per block.
package enum ScenarioBlock: String, CaseIterable, Sendable {
    case workspaces, review, files, git, sessions, settings, mcp, backlog, machines
}

/// Paths from the repository root that a scenario checks: a file, or a folder that ends with `/`.
///
/// Never empty: a scenario that covers nothing would never run on `--changed`.
package struct ScenarioPaths: Sendable, Equatable {
    package let entries: [String]

    /// Covers `first` and `rest`.
    package init(_ first: String, _ rest: String...) {
        entries = [first] + rest
    }

    private init(entries: [String]) {
        self.entries = entries
    }

    /// These entries and those of `groups`, each once, in order.
    package func adding(_ groups: [String]...) -> ScenarioPaths {
        var seen = Set<String>()
        return ScenarioPaths(entries: (entries + groups.joined()).filter { seen.insert($0).inserted })
    }

    /// The first entry that is `file` or a folder holding it.
    package func entry(covering file: String) -> String? {
        entries.first { $0.hasSuffix("/") ? file.hasPrefix($0) : file == $0 }
    }
}

/// The scenarios a set of changed files calls for, and why.
package struct ScenarioPlan: Sendable, Equatable {
    /// A scenario to run and the changed files it covers.
    package struct Pick: Sendable, Equatable {
        package let name: String
        package let files: [String]
    }

    /// Folders of app code: a changed file in one of them that no scenario covers is reported.
    package static let appSources = [
        "Sources/Drakkar/", "Sources/DrakkarUI/", "Sources/DrakkarState/", "Sources/DrakkarTerminal/",
        "Sources/DrakkarModel/", "Sources/DrakkarProtocol/", "Sources/DrakkarHost/", "Sources/DrakkarHostDarwin/",
    ]

    /// The folder of the snapshot harnesses, the files right in it: they draw states for pictures and
    /// never run in a scenario, so a changed one is not app code to cover.
    package static let harnesses = "Sources/Drakkar/Debug/"

    /// True for a file of ``harnesses``, not one in a folder under it such as `Scenarios/`.
    static func isHarness(_ file: String) -> Bool {
        file.hasPrefix(harnesses) && !file.dropFirst(harnesses.count).contains("/")
    }

    /// The scenarios to run, in catalog order.
    package let picks: [Pick]
    /// Changed shared files; any of them runs every scenario.
    package let shared: [String]
    /// Changed app code that no scenario covers.
    package let notCovered: [String]
    /// Changed files outside the app code that no scenario covers: libraries, tests, docs, and app code
    /// deleted from the repository, which no scenario can cover any more, or held by unit tests alone.
    package let outside: [String]

    /// Matches `changed` against the paths of `scenarios` and the `shared` paths; `gone` are the changed
    /// files deleted from the repository, `manual` the paths of runs that go by name only, which a changed
    /// file of theirs never starts and which need no scenario of their own, `unitTested` the code that only tests reach.
    package init(
        changed: [String],
        scenarios: [(name: String, paths: ScenarioPaths)],
        shared: ScenarioPaths,
        gone: Set<String> = [],
        manual: [ScenarioPaths] = [],
        unitTested: ScenarioPaths? = nil,
        alwaysInQuickRun: Set<String>? = nil
    ) {
        let files = Array(Set(changed.filter { !$0.isEmpty })).sorted()
        var sharedFiles: [String] = []
        var notCovered: [String] = []
        var outside: [String] = []
        var covered: [String: [String]] = [:]
        for file in files {
            if shared.entry(covering: file) != nil {
                sharedFiles.append(file)
                continue
            }
            let owners = scenarios.filter { $0.paths.entry(covering: file) != nil }
            if !owners.isEmpty {
                for owner in owners { covered[owner.name, default: []].append(file) }
            } else if Self.appSources.contains(where: file.hasPrefix), !Self.isHarness(file), !gone.contains(file),
                unitTested?.entry(covering: file) == nil,
                !manual.contains(where: { $0.entry(covering: file) != nil })
            {
                notCovered.append(file)
            } else {
                outside.append(file)
            }
        }
        let appFiles = files.filter { $0.hasPrefix("Sources/") && !Self.isHarness($0) }
        picks = scenarios.compactMap { scenario in
            if alwaysInQuickRun == nil, !sharedFiles.isEmpty { return Pick(name: scenario.name, files: sharedFiles) }
            if let own = covered[scenario.name] { return Pick(name: scenario.name, files: own) }
            guard let alwaysInQuickRun, alwaysInQuickRun.contains(scenario.name), !(appFiles + sharedFiles).isEmpty
            else { return nil }
            return Pick(name: scenario.name, files: appFiles.isEmpty ? sharedFiles : appFiles)
        }
        self.shared = alwaysInQuickRun == nil ? sharedFiles : []
        self.notCovered = notCovered
        self.outside = outside
    }

    /// What `Scripts/scenarios.sh --changed` reads: `run<TAB>name<TAB>why` per pick, then
    /// `not covered: <file>` per file, or `none<TAB>why` when nothing runs.
    package var lines: [String] {
        var lines = picks.map { pick in
            let why = shared.isEmpty ? Self.list(pick.files) : "shared \(Self.list(pick.files))"
            return "run\t\(pick.name)\t\(why)"
        }
        lines += notCovered.map { "not covered: \($0)" }
        if picks.isEmpty { lines.append("none\t\(nothingToRun)") }
        return lines
    }

    private var nothingToRun: String {
        if !notCovered.isEmpty { return "no scenario covers the changed app code" }
        if outside.isEmpty { return "nothing changed" }
        let areas = outside.reduce(into: [String]()) { areas, file in
            let area = Self.area(of: file)
            if !areas.contains(area) { areas.append(area) }
        }
        return "only \(areas.joined(separator: ", ")) changed, which no scenario checks"
    }

    /// A harness is the snapshot harnesses, `Sources/<module>/…` its module, `Tests/…` Tests, anything
    /// else its first component.
    private static func area(of file: String) -> String {
        if isHarness(file) { return "the snapshot harnesses" }
        let parts = file.split(separator: "/")
        if parts.count > 2, parts[0] == "Sources" { return String(parts[1]) }
        return String(parts.first ?? Substring(file))
    }

    private static func list(_ files: [String]) -> String {
        guard let first = files.first else { return "" }
        return files.count == 1 ? first : "\(first) and \(files.count - 1) more"
    }
}
#endif
