import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The row of a workspace of several repositories and the project rows of its New workspace form")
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

    @Test("A narrow sidebar drops the labels that do not fit into `+N`, the state stays")
    func narrow() {
        let row = row(note: "working", projects: ["payments-service", "web-frontend"])
        layOut(row, width: 200)
        let line = noteLine(of: row).map(\.text)
        #expect(line.first == "working")
        #expect(!line.contains("web-frontend"))
        #expect(line.last == (line.contains("payments-service") ? "+1" : "+2"))
    }

    @Test("A longer state drops a label, not the `+N` of the rest")
    func longNote() {
        let row = row(note: "working · merged", projects: ["api", "web", "docs"])
        layOut(row, width: 280)
        #expect(noteLine(of: row).map(\.text) == ["working · merged", "api", "+2"])
    }

    // MARK: - New workspace form

    /// The form of `xyz` with xyz-backend (a setup), xyz-admin and xyz-docs (none); xyz-backend and xyz-admin checked.
    private func formBody(_ bench: BenchProject) -> GroupWorkspaceBody {
        let projects = [("xyz-backend", true), ("xyz-admin", false), ("xyz-docs", false)].map { name, hasSetup in
            GroupFormProject(
                name: name,
                path: bench.root.appending(path: name, directoryHint: .isDirectory),
                isRoot: false,
                branch: "main",
                hasSetup: hasSetup
            )
        }
        var form = GroupWorkspaceForm(
            root: "xyz",
            projects: projects,
            workspacesFolder: bench.base.appending(path: "worktrees/xyz", directoryHint: .isDirectory)
        )
        form.toggle("xyz-backend")
        form.toggle("xyz-admin")
        let body = GroupWorkspaceBody(project: bench.store, form: form, suggestedName: "ws-4")
        body.frame = NSRect(x: 0, y: 0, width: 600, height: body.height(forWidth: 600))
        body.layoutSubtreeIfNeeded()
        body.projectRows.forEach { $0.layoutSubtreeIfNeeded() }
        return body
    }

    private func row(_ name: String, in body: GroupWorkspaceBody) throws -> GroupProjectRow {
        try #require(body.projectRows.first { $0.name == name })
    }

    @Test("Shell of the sidebar's menu stays a workspace without an agent; an agent not offered becomes the main one")
    func requestedAgent() async throws {
        let bench = try BenchProject(name: "xyz")
        defer { bench.remove() }
        let shell = formBody(bench)
        shell.fill(from: NewWorkspaceRequest(agent: .shell))
        #expect(await shell.checkedRequest()?.agent == .shell)
        let codex = formBody(bench)
        codex.fill(from: NewWorkspaceRequest(agent: .codex))
        #expect(await codex.checkedRequest()?.agent == bench.store.mainAgent)
    }

    @Test("Only a checked project without a setup says `· no setup`, after its branch and clear of its base")
    func noSetupMark() throws {
        let bench = try BenchProject(name: "xyz")
        defer { bench.remove() }
        let body = formBody(bench)
        let admin = try row("xyz-admin", in: body)
        #expect(try row("xyz-backend", in: body).noSetup.isHidden)
        #expect(!admin.noSetup.isHidden)
        #expect(try row("xyz-docs", in: body).noSetup.isHidden)
        #expect(admin.noSetup.frame.width > 0)
        #expect(admin.noSetup.frame.maxX < admin.baseSelect.frame.minX)
        let branch = try #require(
            admin.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == "on main" }
        )
        #expect(branch.frame.maxX <= admin.noSetup.frame.minX)
    }

    @Test("Clicking `· no setup` opens that project's Workspace settings and leaves it checked")
    func noSetupClick() throws {
        let bench = try BenchProject(name: "xyz")
        defer { bench.remove() }
        let body = formBody(bench)
        var opened: [URL] = []
        body.onOpenWorkspaceSettings = { opened.append($0) }
        let admin = try row("xyz-admin", in: body)
        let mark = admin.noSetup
        // The row's own click toggles it; a click on the mark must land on the mark instead.
        let point = mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: admin.superview)
        let hit = try #require(admin.hitTest(point))
        #expect(hit === mark)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        hit.mouseDown(with: click)
        #expect(opened == [bench.root.appending(path: "xyz-admin", directoryHint: .isDirectory)])
        #expect(body.form.chosen.map(\.name) == ["xyz-backend", "xyz-admin"])
        #expect(admin.accessibilityValue() as? Bool == true)
    }

    @Test("Folder is the workspace's path on one line: no list of its contents, no settings line")
    func folderLine() throws {
        let bench = try BenchProject(name: "xyz")
        defer { bench.remove() }
        let body = formBody(bench)
        let texts = body.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }.map(\.stringValue)
        #expect(texts.contains("Folder"))
        #expect(texts.contains { $0.hasSuffix("/worktrees/xyz/ws-4") })
        #expect(!texts.contains { $0.hasPrefix("Not in the folder") || $0.hasPrefix("worktree · ") })
        #expect(!texts.contains { $0.hasPrefix("Setup, teardown, copy") })
        let buttons = body.subviews.compactMap { $0 as? ChromeButton }.map(\.title)
        #expect(!buttons.contains("Workspace settings…"))
        let folder = try #require(body.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == "Folder" })
        let path = try #require(
            body.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue.hasSuffix("ws-4") }
        )
        #expect(folder.frame.minY == path.frame.minY)
        #expect(path.frame.maxY <= body.bounds.maxY)
    }
}
