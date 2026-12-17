#if DEBUG
import Foundation

/// Scenarios by name, in the order they are listed and run.
///
/// A name goes into `DRAKKAR_SCENARIO`, a folder name and stdout lines: lowercase letters, digits and
/// inner hyphens only.
package struct ScenarioCatalog<Entry> {
    /// The usable names, in listing order.
    package let names: [String]
    /// Names listed more than once or not usable; only the first entry of a repeated name counts.
    package let problems: [String]
    private let entries: [String: Entry]

    /// Lists `entries`.
    package init(_ entries: [(name: String, entry: Entry)]) {
        var names: [String] = []
        var problems: [String] = []
        var byName: [String: Entry] = [:]
        for (name, entry) in entries {
            guard Self.isUsable(name) else {
                problems.append("“\(name)” is not a scenario name: use a-z, 0-9 and inner hyphens")
                continue
            }
            guard byName[name] == nil else {
                problems.append("“\(name)” is listed twice")
                continue
            }
            byName[name] = entry
            names.append(name)
        }
        self.names = names
        self.problems = problems
        self.entries = byName
    }

    /// The scenario named `name`.
    package subscript(name: String) -> Entry? {
        entries[name]
    }

    /// True for a name made of lowercase letters, digits and hyphens that neither starts nor ends with one.
    package static func isUsable(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, let last = name.unicodeScalars.last,
            first != "-", last != "-"
        else { return false }
        return name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
}

/// File names of the screenshots a scenario asks for.
package enum ScenarioShot {
    /// The name of the `index`-th shot (from 1) without extension: `01-project`; `name` is cut to
    /// lowercase letters, digits and hyphens.
    package static func stem(index: Int, name: String) -> String {
        var slug = ""
        for scalar in name.lowercased().unicodeScalars {
            let usable = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
            if usable {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        let number = index < 10 ? "0\(index)" : "\(index)"
        return slug.isEmpty ? number : "\(number)-\(slug)"
    }
}
#endif
