import DrakkarModel
import Foundation
import Testing

@Suite("Flow files")
struct FlowFileTests {
    private static let sample = """
        {
          "future" : {
            "a" : [
              1
            ]
          },
          "groups" : [
            {
              "about" : "Before finishing",
              "enabled" : false,
              "id" : "review",
              "later" : 1,
              "name" : "Review"
            }
          ],
          "items" : [
            {
              "path" : "rules/tone.md"
            },
            {
              "about" : "Asks for tests",
              "enabled" : false,
              "group" : "review",
              "lost" : "block-once",
              "name" : "Test gate",
              "path" : "claude/hooks/gate",
              "pinned" : true
            }
          ],
          "name" : "Default",
          "version" : 2
        }

        """

    private func parse(_ text: String) throws -> (FlowManifest, [String]) {
        var skipped: [FlowFileError] = []
        let manifest = try FlowFile.parseManifest(Data(text.utf8), skipped: &skipped, reserved: ["claude"])
        return (manifest, skipped.map(\.message))
    }

    @Test("flow.json reads and is written back the same, keys Drakkar does not know too")
    func roundTrip() throws {
        let (manifest, skipped) = try parse(Self.sample)
        #expect(skipped.isEmpty)
        #expect(manifest.name == "Default" && manifest.groups.map(\.id) == ["review"])
        #expect(manifest.items[1].lost == .blockOnce && manifest.items[1].otherFields == ["pinned": true])
        #expect(String(bytes: FlowFile.serialize(manifest), encoding: .utf8) == Self.sample)
    }

    @Test("A line keeps the keys Drakkar does not know when what is said of it changes")
    func put() throws {
        var (manifest, _) = try parse(Self.sample)
        manifest.put(FlowLine(FlowPlace(agent: .claude, kind: .hook, name: "gate"), text: "{}"))
        #expect(manifest.items[1].enabled && manifest.items[1].name == nil && manifest.items[1].lost == nil)
        #expect(manifest.items[1].otherFields == ["pinned": true])
        manifest.put(FlowLine(FlowPlace(kind: .rule, name: "new"), title: "New", text: ""))
        #expect(manifest.items.last?.path == "rules/new.md" && manifest.items.last?.name == "New")
    }

    @Test(
        "An entry that does not read is left out and told; the rest reads",
        arguments: [
            (#"{"name": "A", "items": [{"name": "x"}, {"path": "rules/a.md"}]}"#, #"item 1 has no "path""#),
            (
                #"{"name": "A", "items": [{"path": "rules/a.md"}, {"path": 1}]}"#, #"item 2 has no "path""#
            ),
            (
                #"{"name": "A", "items": [{"path": "rules/a.md"}, {"path": "rules/a.md"}]}"#,
                #""rules/a.md" is listed twice in "items"; the first one is used"#
            ),
            (
                #"{"name": "A", "items": [{"path": "rules/a.md"}], "groups": [{"id": "x"}]}"#,
                #"group "x" has no "name""#
            ),
            (
                #"{"name": "A", "items": [{"path": "rules/a.md"}], "groups": [{"id": "claude-x", "name": "X"}]}"#,
                #"group id "claude-x" is not kebab-case, like my-group"#
            ),
        ]
    )
    func skipped(text: String, message: String) throws {
        let (manifest, skipped) = try parse(text)
        #expect(manifest.items.map(\.path) == ["rules/a.md"] && manifest.groups.isEmpty)
        #expect(skipped == [message])
    }

    @Test("The line of an entry that does not read is off: whether the user had turned it off can't be told")
    func offWhenUnread() throws {
        let (manifest, skipped) = try parse(#"{"name": "A", "items": [{"path": "rules/a.md", "enabled": "no"}]}"#)
        #expect(skipped == [#"item "rules/a.md": "enabled" must be true or false"#])
        #expect(manifest.items.map(\.path) == ["rules/a.md"] && manifest.items.first?.enabled == false)
    }

    @Test(
        "A flow.json that is no manifest is refused whole",
        arguments: ["not json", "[]", "{}", #"{"name": "A", "items": {}}"#, #"{"name": "A", "groups": 1}"#]
    )
    func broken(text: String) {
        #expect(throws: FlowFileError.self) { try parse(text) }
    }

    @Test("Lines keep the manifest's order and names; one it lacks comes last, on; one without files is skipped")
    func order() throws {
        let (manifest, _) = try parse(Self.sample)
        let hook = FlowLine(FlowPlace(agent: .claude, kind: .hook, name: "gate"), text: "{}")
        let extra = FlowLine(FlowPlace(kind: .rule, name: "extra"), text: "x")
        let flow = Flow(slug: "a", manifest: manifest, lines: [extra, hook])
        #expect(flow.lines.map(\.id) == ["claude/hooks/gate", "rules/extra.md"])
        #expect(flow.lines[0].title == "Test gate" && !flow.lines[0].enabled && flow.lines[0].group == "review")
        #expect(flow.lines[1].title == "extra" && flow.lines[1].enabled)
    }

    @Test("hook.json is any JSON with an object hooks; its events, keys and the rest come through as they are")
    func hooks() throws {
        let text = #"{"hooks": {"MadeUpEvent": [{"matcher": "x", "made-up": 1}]}, "extra": [true]}"#
        let (events, other) = try FlowFile.hooks(in: text)
        #expect(events == ["MadeUpEvent": [["matcher": "x", "made-up": 1]]])
        #expect(other == ["extra": [true]])
        for bad in ["", "{", "[]", "{}", #"{"hooks": []}"#] {
            #expect(throws: FlowFileError.self) { try FlowFile.hooks(in: bad) }
        }
    }
}
