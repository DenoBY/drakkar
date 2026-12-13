import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

private func makeView() -> DiffView {
    let patch = [
        "diff --git a/app.py b/app.py",
        "--- a/app.py",
        "+++ b/app.py",
        "@@ -50,4 +50,4 @@ def run():",
        "     start()",
        "-    stop(now=True)",
        "-    wait()",
        "+    stop(now=False)",
        "     done()",
        "+    log()",
    ]
    var lines = (1...100).map { "    step(\($0))" }
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    lines[52] = "    log()"
    let view = DiffView(options: DiffView.Options(lines: .review))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.document = DiffDocument(diff: GitParser.unifiedDiff(patch.joined(separator: "\n"))[0], newFileLines: lines)
    view.layoutSubtreeIfNeeded()
    return view
}

private final class Recorder: DiffViewDelegate {
    var told: [AskCode?] = []
    var asked: [AskCode] = []

    func diffViewDidChangeSelection(_ diffView: DiffView) {
        told.append(diffView.selectedCode)
    }

    func diffView(_ diffView: DiffView, askAbout code: AskCode) {
        asked.append(code)
    }
}

private func item(_ title: String, in entries: [MenuEntry]) -> MenuItem? {
    entries.compactMap { entry -> MenuItem? in
        guard case .item(let item) = entry, item.title == title else { return nil }
        return item
    }.first
}

@MainActor
@Suite("Ask from Review's diff")
struct DiffViewAskTests {
    @Test("Selected rows tell Ask their new-file lines and code; the cursor's line alone tells nothing")
    func selectionTellsAsk() {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        view.placeCursor(on: .new(52))
        #expect(view.selectedCode == nil)
        #expect(recorder.told.isEmpty)

        view.selectLines(from: .old(51), to: .new(52))
        let code = AskCode(path: "app.py", lines: 51...52, text: "    stop(now=False)\n    done()")
        #expect(view.selectedCode == code)
        #expect(recorder.told == [code])

        view.placeCursor(on: .new(53))
        #expect(recorder.told == [code, nil])
    }

    @Test("Ask about lines sits after Add note with Ask's shortcut and asks about the pick")
    func menuItem() throws {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        view.askKeys = "⇧⌘A"
        view.selectLines(from: .new(51), to: .new(53))
        let entries = try #require(view.lineMenuEntries(at: nil))
        let titles = entries.compactMap { entry -> String? in
            guard case .item(let item) = entry else { return nil }
            return item.title
        }
        let note = try #require(titles.firstIndex(of: "Add note to lines 51–53…"))
        #expect(titles[note + 1] == "Ask about lines 51–53")
        let ask = try #require(item("Ask about lines 51–53", in: entries))
        #expect(ask.key == "⇧⌘A")
        ask.action?()
        #expect(recorder.asked.map(\.lines) == [51...53])

        view.revision = "a41c9e2"
        #expect(item("Ask about lines 51–53", in: try #require(view.lineMenuEntries(at: nil))) == nil)
    }
}
