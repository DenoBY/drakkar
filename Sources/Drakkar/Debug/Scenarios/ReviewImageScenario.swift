#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarUI
import Foundation

/// Review of a changed image: Changes shows HEAD's version left and the disk's right, each captioned and with its
/// pixels and bytes under it; Return puts the keyboard in the picture, and `w` from there shows the new version
/// alone in Whole file.
///
/// Then a workspace of a folder of several repositories renames backend's PNG unchanged, which git prints no patch
/// for: Review of the workspace vs develop shows it as pictures too, not as text without changes.
enum ReviewImageScenario {
    static let image = "assets/logo.png"
    static let old = (width: 40, height: 20)
    static let new = (width: 64, height: 32)
    static let folder = "mail"
    static let renamedFrom = "public/email/game-finished.png"
    static let renamedTo = "public/email/mini-app-finished.png"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewPictureCompare.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarState/Review/ReviewStore+Pictures.swift",
            "Sources/DrakkarUI/Files/PictureViewer.swift",
            "Sources/DrakkarHost/Git/CLIGitClient.swift",
            "Sources/DrakkarState/Review/ReviewStore+Projects.swift",
        ),
        summary:
            "A changed PNG in Review: Before and After with their sizes in Changes, the new one alone in Whole file; "
            + "a PNG renamed unchanged in a workspace of a folder of several, vs develop, as pictures too"
    ) { s in
        let oldBytes = try FilesImageViewerScenario.png(width: old.width, height: old.height)
        let newBytes = try FilesImageViewerScenario.png(width: new.width, height: new.height)
        let repo = try await s.prepare("Make shop with \(image) committed, then draw it again larger, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            let file = repo.appending(path: image)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try oldBytes.write(to: file)
            try await s.disk.commit("Add the logo", writing: [:], in: repo)
            try newBytes.write(to: file)
            return repo
        }
        let window = try await s.openProject(repo)
        let oldInfo = "\(old.width) × \(old.height) · \(UnreadableText.size(oldBytes.count))"
        let newInfo = "\(new.width) × \(new.height) · \(UnreadableText.size(newBytes.count))"

        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(image, in: window)
        }

        try await s.step("Click \(image) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(image, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try ScenarioCheckFailure.requireEqual(diff.mode, .changes, "the diff mode")
            let before = try s.ui.label("Before", in: window)
            let after = try s.ui.label("After", in: window)
            try s.check(
                before.convert(before.bounds, to: nil).maxX < after.convert(after.bounds, to: nil).minX,
                "Before left of After",
                got: "After first"
            )
            _ = try s.ui.label(oldInfo, in: window)
            _ = try s.ui.label(newInfo, in: window)
        }
        await s.shot("changes", of: window)

        try await s.step("Press Return to go into the picture") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(
                FilesImageViewerScenario.viewerHasKeyboard(window),
                "the keyboard in the picture",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Type w (Whole file)") {
            s.user.type("w", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.diffView(in: window).mode, .wholeFile, "the diff mode")
            try s.check(s.ui.labels("Before", in: window).isEmpty, "no Before", got: "Before shown")
            _ = try s.ui.label("After", in: window)
            _ = try s.ui.label(newInfo, in: window)
        }
        await s.shot("whole-file", of: window)

        try await renamedInFolder(s)
    }

    /// A workspace of `mail`, backend and frontend, from develop renames backend's PNG unchanged; Review of the
    /// workspace vs develop shows the PNG as pictures.
    private static func renamedInFolder(_ s: ScenarioContext) async throws {
        let bytes = try FilesImageViewerScenario.png(width: old.width, height: old.height)
        let root = try await s.prepare("Make \(folder) without git, holding backend on develop with a PNG and frontend")
        {
            let backend = try await s.disk.makeGitRepository("\(folder)/backend")
            try await s.disk.git(["switch", "--quiet", "-c", "develop"], in: backend)
            let file = backend.appending(path: renamedFrom)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try bytes.write(to: file)
            try await s.disk.commit("Add the picture", writing: [:], in: backend)
            let frontend = try await s.disk.makeGitRepository("\(folder)/frontend")
            try await s.disk.commit("Add the readme", writing: ["README.md": "# frontend\n"], in: frontend)
            return backend.deletingLastPathComponent()
        }
        var opened: NSWindow?
        try await s.step("Open \(folder) as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(project.repository.isMultiRepo, "several repositories", got: "\(project.repository)")
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(folder)")
        let project = try s.ui.project(at: root)
        let backend = try await ReviewGroupDefinitionScenario.newWorkspace(project: project, window: window, s: s)
        try await s.prepare("The workspace's claude renames backend's \(renamedFrom) with git mv") {
            _ = try await s.disk.git(["mv", renamedFrom, renamedTo], in: backend)
        }

        let workspace = try s.found(project.workspaces.first { $0.record.groupID != nil }, "the workspace")
        let path = "backend/\(renamedTo)"
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Review", in: window)
        }
        try await s.step("Click Review", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Review", in: window))
        } expect: {
            _ = try s.ui.changedFileRow(path, in: window)
            let review = try s.found(s.app.store.reviews?.store(for: project), "the folder's review")
            try ScenarioCheckFailure.requireEqual(review.comparison, .sinceBase, "the comparison")
            try ScenarioCheckFailure.requireEqual(
                review.slice(of: "backend/")?.compareBase,
                "develop",
                "backend's base"
            )
        }

        let info = "\(old.width) × \(old.height) · \(UnreadableText.size(bytes.count))"
        try await s.step("Click \(path) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(path, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try ScenarioCheckFailure.requireEqual(diff.document?.diff.unreadable, .binary, "why the diff has no lines")
            _ = try s.ui.label("Before", in: window)
            _ = try s.ui.label("After", in: window)
            try ScenarioCheckFailure.requireEqual(s.ui.labels(info, in: window).count, 2, "the captions \(info)")
        }
        await s.shot("renamed-in-folder", of: window)
    }
}
#endif
