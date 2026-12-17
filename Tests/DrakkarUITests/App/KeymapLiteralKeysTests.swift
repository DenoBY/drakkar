import Foundation
import Testing

@testable import DrakkarUI

@Suite("Shortcuts of Settings › Keymap are not typed into the app's strings")
struct KeymapLiteralKeysTests {
    private static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources")

    /// Strings with a window command's keys that mean something else: a Settings tree's own Duplicate, and a
    /// search word of Settings.
    private static let allowed: Set<String> = [
        "DrakkarUI/Settings/SettingsAutomationsPage.swift ⌘D",
        "DrakkarUI/Settings/SettingsFlowsPage.swift ⌘D",
        "DrakkarUI/Settings/SettingsCatalog.swift ⌘W",
    ]

    private static let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]

    @Test("No string outside Keymap and the debug harnesses holds a window command's default keys")
    func noTypedKeys() throws {
        let keys = Set(Keymap.commands.filter { $0.scope == .window }.map(\.defaultKeys).filter { !$0.isEmpty })
        var found: [String] = []
        for file in try Self.swiftFiles() {
            let relative = String(file.path.dropFirst(Self.sources.path.count + 1))
            if relative.hasPrefix("Drakkar/Debug/") || relative == "DrakkarUI/App/Keymap.swift" { continue }
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                for literal in Self.literals(in: line) {
                    for key in keys where Self.holds(literal, key) && !Self.allowed.contains("\(relative) \(key)") {
                        found.append("\(relative): \(key) in \(literal)")
                    }
                }
            }
        }
        #expect(found.isEmpty, "Take them from Keymap: \(found)")
    }

    private static func swiftFiles() throws -> [URL] {
        let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    private static func literals(in line: Substring) -> [Substring] {
        line.matches(of: /"(?:[^"\\]|\\.)*"/).map(\.output)
    }

    /// Whether `literal` names `key` whole: not as the end of a longer chord, nor as the start of a word.
    private static func holds(_ literal: Substring, _ key: String) -> Bool {
        var rest = literal[...]
        while let range = rest.range(of: key) {
            let before = range.lowerBound > literal.startIndex ? literal[literal.index(before: range.lowerBound)] : " "
            let after = range.upperBound < literal.endIndex ? literal[range.upperBound] : " "
            if !modifiers.contains(before), !(after.isLetter || after.isNumber) { return true }
            rest = literal[range.upperBound...]
        }
        return false
    }
}
