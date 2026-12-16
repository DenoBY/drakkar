#if DEBUG
import DrakkarCore
import Testing

@Test("The catalog finds scenarios by name and lists them in order")
func catalogLookup() {
    let catalog = ScenarioCatalog([("agent-status", 1), ("workspace", 2), ("split-close", 3)])
    #expect(catalog.names == ["agent-status", "workspace", "split-close"])
    #expect(catalog["workspace"] == 2)
    #expect(catalog["unknown"] == nil)
    #expect(catalog.problems.isEmpty)
}

@Test("A name listed twice keeps its first entry and is reported")
func catalogDuplicates() {
    let catalog = ScenarioCatalog([("workspace", 1), ("workspace", 2)])
    #expect(catalog.names == ["workspace"])
    #expect(catalog["workspace"] == 1)
    #expect(catalog.problems == ["“workspace” is listed twice"])
}

@Test("Names are lowercase letters, digits and inner hyphens")
func catalogNames() {
    for good in ["agent-status", "a", "split2"] { #expect(ScenarioCatalog<Int>.isUsable(good)) }
    for bad in ["", "--list", "Open", "split close", "end-", "über"] { #expect(!ScenarioCatalog<Int>.isUsable(bad)) }
    let catalog = ScenarioCatalog([("--list", 1)])
    #expect(catalog.names.isEmpty)
    #expect(catalog.problems.count == 1)
}

@Test("Screenshot names are numbered and cut to safe characters")
func shotStems() {
    #expect(ScenarioShot.stem(index: 1, name: "opened") == "01-opened")
    #expect(ScenarioShot.stem(index: 12, name: "Close the pane?") == "12-close-the-pane")
    #expect(ScenarioShot.stem(index: 3, name: "  ") == "03")
}
#endif
