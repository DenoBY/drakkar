#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarUI
import Foundation

/// A changed image of a commit opened from the Git log: its tab shows the parent's version left and the commit's
/// right in Changes, each with its pixels and bytes, the keyboard in the picture; `w` from there shows the commit's
/// version alone in Whole file.
enum GitLogImageScenario {
    static let image = "assets/logo.png"
    static let old = (width: 40, height: 20)
    static let new = (width: 64, height: 32)

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/CommitDiffTabView.swift",
            "Sources/DrakkarState/Git/CommitFileDiff.swift",
            "Sources/DrakkarUI/Review/ReviewPictureCompare.swift",
            "Sources/DrakkarState/Review/ReviewStore+Pictures.swift",
        ),
        summary:
            "A changed PNG of a commit opened from the Git log: Before and After with their sizes in Changes, the "
            + "new one alone in Whole file"
    ) { s in
        let oldBytes = try FilesImageViewerScenario.png(width: old.width, height: old.height)
        let newBytes = try FilesImageViewerScenario.png(width: new.width, height: new.height)
        let repo = try await s.prepare("Make shop with \(image) committed, then a commit drawing it larger") {
            let repo = try await s.disk.makeGitRepository("shop")
            let file = repo.appending(path: image)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try oldBytes.write(to: file)
            try await s.disk.commit("Add the logo", writing: [:], in: repo)
            try newBytes.write(to: file)
            try await s.disk.commit("Draw the logo larger", writing: [:], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let oldInfo = "\(old.width) × \(old.height) · \(UnreadableText.size(oldBytes.count))"
        let newInfo = "\(new.width) × \(new.height) · \(UnreadableText.size(newBytes.count))"

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            _ = try GitLogDetailsScenario.logFileRow(image, in: window, s: s)
        }

        try await s.step("Click \(image) in the commit's files", within: .seconds(20)) {
            try s.user.press(try GitLogDetailsScenario.logFileRow(image, in: window, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.activeTab?.commitFile?.path, image, "the tab in front")
            try ScenarioCheckFailure.requireEqual(try s.ui.diffView(in: window).mode, .changes, "the diff mode")
            let before = try s.ui.label("Before", in: window)
            let after = try s.ui.label("After", in: window)
            try s.check(
                before.convert(before.bounds, to: nil).maxX < after.convert(after.bounds, to: nil).minX,
                "Before left of After",
                got: "After first"
            )
            _ = try s.ui.label(oldInfo, in: window)
            _ = try s.ui.label(newInfo, in: window)
            try s.check(
                FilesImageViewerScenario.viewerHasKeyboard(window),
                "the keyboard in the picture",
                got: s.ui.focus(in: window)
            )
        }
        await s.shot("changes", of: window)

        try await s.step("Type w (Whole file)") {
            s.user.type("w", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.diffView(in: window).mode, .wholeFile, "the diff mode")
            try s.check(s.ui.labels("Before", in: window).isEmpty, "no Before", got: "Before shown")
            _ = try s.ui.label("After", in: window)
            _ = try s.ui.label(newInfo, in: window)
        }
        await s.shot("whole-file", of: window)
    }
}
#endif
