#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Find in files on a Laravel-like project: the matches come by the kind of file; the ignored `.env` comes last, from
/// the second pass over the files git ignores; the lock file and the log are left out until Include excluded brings
/// them back under "Other files", counted as ignored; the preview holds the whole file of the selected match, opens on
/// its line and scrolls by itself, the list staying where it is; a text only `.env` holds is found, never "No matches".
enum FindInFilesScenario {
    static let query = "exportRows"
    /// A service of 80 lines whose match is on line 40, far from both ends.
    static let service = "app/Services/ExportService.php"
    static let serviceLine = 40
    static let action = "app/Actions/AccountExportButton.php"
    static let test = "tests/Feature/ExportTest.php"
    static let config = "config/export.yaml"
    static let lock = "composer.lock"

    static let files: [String: String] = [
        service: serviceText,
        action: "<?php\n\nnamespace App\\Actions;\n\nclass AccountExportButton\n{\n    // exportRows\n}\n",
        test: "<?php\n\n// exportRows of an account\n",
        config: "export:\n  method: exportRows\n",
        lock: "{\n    \"hash\": \"exportRows\"\n}\n",
        ".gitignore": "/storage/logs\n.env\n",
    ]
    /// Ignored by git and left out by default as a log.
    static let log = "storage/logs/laravel.log"
    /// Ignored by git, searched by default in the second pass.
    static let env = ".env"
    static let envMatch = "\(env):1 · EXPORT_METHOD=exportRows"

    /// The matches of the files git knows top to bottom: code, then tests, then configuration, the lock file last.
    static let known = [
        "\(action):7 · // exportRows",
        "\(service):\(serviceLine) · public function exportRows(array $rows): array",
        "\(test):3 · // exportRows of an account",
        "\(config):2 · method: exportRows",
        "\(lock):2 · \"hash\": \"exportRows\"",
    ]
    /// With Include excluded: the ignored files' matches after them, by kind too.
    static let ranked = known + [envMatch, "\(log):1 · local.ERROR: exportRows failed"]

    static var serviceText: String {
        var lines = ["<?php", "", "namespace App\\Services;", "", "class ExportService", "{"]
        while lines.count < serviceLine - 1 { lines.append("    // line \(lines.count + 1)") }
        lines.append("    public function exportRows(array $rows): array")
        while lines.count < 79 { lines.append("    // line \(lines.count + 1)") }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/FindInFilesPanel.swift",
            "Sources/DrakkarUI/Files/HitPreview.swift",
            "Sources/DrakkarState/Files/FileSearch.swift",
            "Sources/DrakkarState/Files/FileSearch+Projects.swift",
            "Sources/DrakkarModel/Files/SearchFileKind.swift",
            "Sources/DrakkarHost/Files/DiskFiles+Search.swift",
        ).adding(Scenarios.hostFiles),
        summary: "⇧⌘F: matches by kind of file, the ignored .env's last, generated under Other files; the preview "
            + "holds the whole file, opens on the match and scrolls without moving the list; a text only .env has is "
            + "found"
    ) { s in
        let repo = try await s.prepare("Make shop: an 80-line service, a test, config, a lock, a log and .env") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the shop", writing: files, in: repo)
            try s.disk.write("local.ERROR: exportRows failed\n", to: log, in: repo)
            try s.disk.write("EXPORT_METHOD=exportRows\n", to: env, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⇧⌘F (Find in Files…)") {
            try s.user.press("F", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
        }

        try await s.step("Type “\(query)”") {
            s.user.type(query, in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            // The lock file and the log are left out by default; the ignored .env comes after the others.
            try ScenarioCheckFailure.requireEqual(
                names,
                Array(known.prefix(4)) + [envMatch],
                "the matches by kind of file, .env last"
            )
            try requireHeadings([], in: window, inside: panel, s: s)
            _ = try s.ui.label("5 matches in 5 files · 1 ignored", in: window)
        }
        await s.shot("ranked", of: window)

        try await s.step("Tick Include excluded") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(try s.ui.checkbox("Include excluded", in: window, inside: panel))
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            try ScenarioCheckFailure.requireEqual(names, ranked, "the matches, the lock file and the log last")
            try requireHeadings([4], in: window, inside: panel, s: s)
            _ = try s.ui.label("7 matches in 7 files · 3 ignored", in: window)
        }
        await s.shot("ranked-with-excluded", of: window)

        let serviceHit = "\(service):\(serviceLine) · public function exportRows(array $rows): array"
        try await s.step("Click the match in \(service)") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(try s.ui.drawnRow(serviceHit, inListLabeled: "Matches", in: window, inside: panel))
        } expect: {
            let lines = try previewLines(in: window, s: s)
            try requireCentred(serviceLine, of: 80, in: lines, s: s)
        }
        await s.shot("preview-on-match", of: window)

        var listTop: CGFloat = 0
        var firstInSight = 0
        try await s.step("Scroll the preview down with the wheel") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            listTop = try resultsClip(in: window, inside: panel, s: s).bounds.minY
            firstInSight = try previewLines(in: window, s: s).linesInSight?.lowerBound ?? 0
            let lines = try previewLines(in: window, s: s)
            let scroll = try s.found(lines.enclosingScrollView, "the preview's scroll view")
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: 600), in: window)
        } expect: {
            let lines = try previewLines(in: window, s: s)
            let sight = try s.found(lines.linesInSight, "lines in sight")
            try s.check(
                sight.lowerBound >= firstInSight + 10,
                "the file ten lines or more further down than line \(firstInSight)",
                got: "\(sight)"
            )
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let top = try resultsClip(in: window, inside: panel, s: s).bounds.minY
            try s.check(top == listTop, "the list where it was, at \(listTop)", got: "at \(top)")
        }
        await s.shot("preview-scrolled", of: window)

        try await s.step("Press ↑: the match before, the preview on its line") {
            s.user.pressInFocus(String(Arrow.up), [], in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let selected = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? [])
                .first { $0.object.isAccessibilitySelected?() == true }
            try s.check(
                selected?.name.hasPrefix(action) == true,
                "the match in \(action) selected",
                got: selected?.name ?? "none"
            )
            let lines = try previewLines(in: window, s: s)
            try requireCentred(7, of: 8, in: lines, s: s)
        }

        try await s.step("Press Esc, ⇧⌘F and type “EXPORT_METHOD”, which only the ignored .env holds") {
            s.user.pressInFocus("\u{1b}", [], in: window)
            try s.user.press("F", .command, in: window)
            s.user.type("EXPORT_METHOD", in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            try ScenarioCheckFailure.requireEqual(names, [envMatch], "the match of the second pass")
            _ = try s.ui.label("1 match in 1 file · 1 ignored", in: window)
        }
        await s.shot("ignored-only", of: window)
    }

    /// The list reads "Other files" as text right before each match of `indices`, and nowhere else.
    static func requireHeadings(
        _ indices: [Int],
        in window: NSWindow,
        inside panel: NSView,
        s: ScenarioContext
    ) throws {
        let list = s.ui.views(in: window).first {
            $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Matches" && $0.isDescendant(of: panel)
        }
        let children = (list?.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        let headings = children.indices.filter { children[$0].accessibilityRole() == .staticText }
        let labels = headings.map { children[$0].accessibilityLabel() ?? "" }
        try ScenarioCheckFailure.requireEqual(labels, indices.map { _ in "Other files" }, "the list's headings")
        try ScenarioCheckFailure.requireEqual(headings, indices, "the headings' places among the rows")
    }

    static func previewLines(in window: NSWindow, s: ScenarioContext) throws -> HitPreviewLines {
        try s.found(
            s.ui.views(in: window).first { $0 is HitPreviewLines } as? HitPreviewLines,
            "the preview's lines"
        )
    }

    /// The match's line is in sight and as near the middle as the file lets it be.
    static func requireCentred(_ line: Int, of count: Int, in lines: HitPreviewLines, s: ScenarioContext) throws {
        try ScenarioCheckFailure.requireEqual(lines.hitLine, line, "the preview's match line")
        let sight = try s.found(lines.linesInSight, "lines in sight")
        try s.check(sight.contains(line), "line \(line) in sight", got: "\(sight)")
        let middle = (sight.lowerBound + sight.upperBound) / 2
        let fits = sight.lowerBound == 1 || sight.upperBound == count
        try s.check(fits || abs(middle - line) <= 1, "line \(line) in the middle", got: "\(sight)")
    }

    /// The clip view of the list of matches.
    static func resultsClip(in window: NSWindow, inside panel: NSView, s: ScenarioContext) throws -> NSClipView {
        let list = s.ui.views(in: window).first {
            $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Matches" && $0.isDescendant(of: panel)
        }
        return try s.found(list?.enclosingScrollView?.contentView, "the list of matches' clip view")
    }
}
#endif
