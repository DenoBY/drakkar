#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarUI
import Foundation

/// Review of a changed image: Changes shows HEAD's version left and the disk's right, each captioned and with its
/// pixels and bytes under it; Return puts the keyboard in the picture, and `w` from there shows the new version
/// alone in Whole file.
enum ReviewImageScenario {
    static let image = "assets/logo.png"
    static let old = (width: 40, height: 20)
    static let new = (width: 64, height: 32)

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewPictureCompare.swift",
            "Sources/DrakkarUI/Review/ReviewView.swift",
            "Sources/DrakkarState/Review/ReviewStore+Pictures.swift",
            "Sources/DrakkarUI/Files/PictureViewer.swift",
        ),
        summary:
            "A changed PNG in Review: Before and After with their sizes in Changes, the new one alone in Whole file"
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
    }
}
#endif
