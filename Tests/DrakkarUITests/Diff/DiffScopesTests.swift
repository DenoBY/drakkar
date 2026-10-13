import DrakkarUI
import Testing

private let python = [
    "import os",
    "",
    "class Connection:",
    "    PROTOCOL = 2",
    "",
    "    def open(self) -> None:",
    "        argv = []",
    "",
    "    def close(self) -> None:",
    "        pass",
    "    retries = 3",
]

private func scopes(_ lines: [String]) -> DiffScopes {
    DiffScopes(lines: lines.enumerated().map { (number: $0.offset + 1, text: $0.element) })
}

@Test("A line's scope is the nearest definition above it indented less")
func enclosingByIndent() {
    let scopes = scopes(python)
    #expect(scopes.enclosing(line: 7, text: python[6])?.line == 6)
    #expect(scopes.enclosing(line: 4, text: python[3])?.line == 3)
    #expect(scopes.enclosing(line: 11, text: python[10])?.text == "class Connection:")
}

@Test("A blank line belongs to the nearest definition above")
func blankLine() {
    #expect(scopes(python).enclosing(line: 8, text: "")?.line == 6)
}

@Test("A definition is not its own scope, and top-level code has none")
func noScope() {
    let scopes = scopes(python)
    #expect(scopes.enclosing(line: 3, text: python[2]) == nil)
    #expect(scopes.enclosing(line: 1, text: python[0]) == nil)
}

@Test("Swift, TypeScript and Rust definitions are found, plain statements are not")
func definitions() {
    let found = scopes([
        "package final class DiffView: NSView {",
        "    @MainActor private static func make() {",
        "    override init(frame: NSRect) {",
        "export default async function load() {",
        "pub fn main() {",
        "extension DiffView {",
        "    let definition = 1",
        "    return classify(x)",
    ])
    #expect(found.definitions.map(\.line) == [1, 2, 3, 4, 5, 6])
}
