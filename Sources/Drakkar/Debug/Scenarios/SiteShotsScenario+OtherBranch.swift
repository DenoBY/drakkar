#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

extension SiteShotsScenario {
    static let otherBranch = "feature/export-csv"

    static let otherBranchStill = Shot.still("review-other-branch") { site, s in
        try await closeSettings(s: s)
        try await setAskPanel(shown: false, site, s: s)
        try await closeReview(site.project, in: site.window, s: s)
        try await s.prepare("bookmarks has an origin; a teammate’s \(otherBranch) came from there") {
            try await makeOtherBranch(site, s: s)
        }
        try await openMainReview(site, s: s)
        try await pickOtherBranch(site, s: s)
        try await showChangedFile("bookmarks/app.py", site, s: s)
        try await pause(2)
        try await dismissLanguageServers(in: site.window, s: s)
    }

    private static func makeOtherBranch(_ site: Site, s: ScenarioContext) async throws {
        let origin = try await s.disk.addOrigin("bookmarks.git", to: site.repo)
        let copy = try await s.disk.clone(origin, as: "bookmarks-export")
        _ = try await s.disk.git(["switch", "-q", "-c", otherBranch], in: copy)
        try await s.disk.commit(
            "Write bookmarks as CSV",
            writing: ["bookmarks/export.py": exportModule, "tests/test_export.py": exportTest],
            in: copy
        )
        let app = try s.disk.read("bookmarks/app.py", in: copy)
        let readme = try s.disk.read("README.md", in: copy)
        let edited = appEdits.reduce(app) { $0.replacing($1.old, with: $1.new) }
        try await s.disk.commit("Serve GET /bookmarks.csv", writing: ["bookmarks/app.py": edited], in: copy)
        let curl = "curl localhost:8000/bookmarks\n"
        try await s.disk.commit(
            "Show the export in the README",
            writing: [
                "README.md": readme.replacing(curl, with: curl + "curl localhost:8000/bookmarks.csv -o bookmarks.csv\n")
            ],
            in: copy
        )
        _ = try await s.disk.git(["push", "-q", site.repo.path(percentEncoded: false), otherBranch], in: copy)
        await site.project.refreshGit()
    }

    private static func openMainReview(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let project = site.project
        let tab = try s.found(project.tabState.tab(for: project.main), "a tab of main")
        try await s.prepare("The user clicks main in the sidebar") {
            project.showPlace(project)
            project.viewState.show(.workspaces)
            project.tabState.activate(tab)
        }
        try await s.step("Choose View › Review", within: .seconds(30)) {
            try s.user.openReview(in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.compareText(in: window),
                "main ⇄ origin/main",
                "the sides"
            )
        }
    }

    private static func pickOtherBranch(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.step("Click main ⇄ origin/main") {
            try ReviewSwapScenario.compareSwitch(in: window, s: s).pressBase()
        } expect: {
            _ = try s.ui.label("main has no changes against origin/main.", in: window)
        }
        try await s.step("Click it again") {
            try ReviewSwapScenario.compareSwitch(in: window, s: s).pressBase()
        } expect: {
            _ = try s.ui.menuItem(otherBranch, in: window)
        }
        try await s.step("Click \(otherBranch)") {
            try s.user.press(try s.ui.menuItem(otherBranch, in: window))
        } expect: {
            _ = try ReviewSwapScenario.swapButton(showing: otherBranch, in: window, s: s)
        }
        try await s.step("Click ⇄") {
            try s.user.press(try ReviewSwapScenario.swapButton(showing: otherBranch, in: window, s: s))
        } expect: {
            for file in ["bookmarks/app.py", "bookmarks/export.py", "tests/test_export.py", "README.md"] {
                _ = try s.ui.changedFileRow(file, in: window)
            }
            try ScenarioCheckFailure.requireEqual(
                try s.ui.compareText(in: window),
                "\(otherBranch) ⇄ main",
                "the sides"
            )
            _ = try s.ui.label("Read only: the folder is on main", in: window)
        }
    }

    private static let appEdits: [(old: String, new: String)] = [
        (
            "from bookmarks.store import Store\n",
            "from bookmarks.export import to_csv\nfrom bookmarks.store import Store\n"
        ),
        (
            "            self.reply(200, [b.to_dict() for b in store.all()])\n",
            """
                        self.reply(200, [b.to_dict() for b in store.all()])
                    elif self.path == "/bookmarks.csv":
                        self.send(200, to_csv(store.all()).encode(), "text/csv")

            """
        ),
        (
            "        payload = json.dumps(body).encode()\n",
            """
                    self.send(status, json.dumps(body).encode(), "application/json")

                def send(self, status: int, payload: bytes, kind: str) -> None:

            """
        ),
        (
            "self.send_header(\"Content-Type\", \"application/json\")",
            "self.send_header(\"Content-Type\", kind)"
        ),
    ]

    private static let exportModule = """
        \"\"\"Bookmarks as a CSV file, for a spreadsheet.\"\"\"
        import csv
        import io

        from bookmarks.store import Bookmark

        FIELDS = ["url", "title", "created"]


        def to_csv(bookmarks: list[Bookmark]) -> str:
            out = io.StringIO()
            rows = csv.DictWriter(out, FIELDS, extrasaction="ignore")
            rows.writeheader()
            for bookmark in bookmarks:
                rows.writerow(bookmark.to_dict())
            return out.getvalue()

        """

    private static let exportTest = """
        import csv
        import io
        import unittest

        from bookmarks.export import to_csv
        from bookmarks.store import Store


        class ExportTest(unittest.TestCase):
            def test_a_row_for_each_bookmark(self) -> None:
                store = Store()
                store.add("https://example.com/a", "First, with a comma")
                store.add("https://example.com/b")
                rows = list(csv.DictReader(io.StringIO(to_csv(store.all()))))
                self.assertEqual([row["title"] for row in rows], ["", "First, with a comma"])

            def test_an_empty_store(self) -> None:
                self.assertEqual(to_csv([]).strip(), "url,title,created")


        if __name__ == "__main__":
            unittest.main()

        """
}
#endif
