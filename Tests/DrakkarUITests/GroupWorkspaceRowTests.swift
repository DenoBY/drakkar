import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The row of a workspace of several repositories")
struct GroupWorkspaceRowTests {
    private func row(note: String, projects: [String]) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        var content = WorkspaceRowContent(
            name: "payments-v2",
            note: note,
            status: .working,
            noteColor: Theme.Color.textMuted,
            isCurrent: false,
            diff: (86, 12),
            hint: nil
        )
        content.projects = GroupRowProjects(projects)
        row.show(content)
        return row
    }

    private func layOut(_ row: WorkspaceRowView, width: CGFloat) {
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.height(forWidth: width))
        row.layoutSubtreeIfNeeded()
    }

    /// The texts on the note's line, left to right, in the row's coordinates: the note, the labels, `+N`.
    private func noteLine(of row: WorkspaceRowView) -> [(text: String, frame: NSRect)] {
        func labels(_ view: NSView) -> [TextLabel] {
            view.subviews.flatMap { ($0 as? TextLabel).map { [$0] } ?? labels($0) }
        }
        let name = labels(row).first { $0.stringValue == row.accessibilityLabel() }
        let noteTop = name.map { $0.convert($0.bounds, to: row).maxY } ?? 0
        return labels(row)
            .filter { !$0.isHiddenOrHasHiddenAncestor && $0.frame.width > 0 }
            .map { ($0.stringValue, $0.convert($0.bounds, to: row)) }
            // The note's line is under the name; the `+a −d` chip is level with both.
            .filter { $0.frame.minY >= noteTop - 1 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    @Test("The state, then two projects outlined, then how many more")
    func labels() {
        let row = row(note: "working", projects: ["api", "web", "docs"])
        layOut(row, width: 280)
        let line = noteLine(of: row).map(\.text)
        #expect(line.starts(with: ["working", "api", "web", "+1"]))
    }

    @Test("A narrow sidebar drops the labels that do not fit, the state stays")
    func narrow() {
        let row = row(note: "working", projects: ["payments-service", "web-frontend"])
        layOut(row, width: 200)
        let line = noteLine(of: row).map(\.text)
        #expect(line.first == "working")
        #expect(!line.contains("web-frontend"))
    }

    @Test("A workspace of one repository has no labels")
    func none() {
        let row = WorkspaceRowView()
        row.show(
            WorkspaceRowContent(
                name: "fix-login",
                note: "needs you",
                status: .waiting,
                noteColor: Theme.Color.statusWaiting,
                isCurrent: false,
                diff: nil,
                hint: nil
            )
        )
        layOut(row, width: 280)
        #expect(noteLine(of: row).map(\.text) == ["needs you"])
    }
}
