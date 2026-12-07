import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Files status bar")
struct FilesStatusFitTests {
    /// Every character 1 point wide, so widths read as lengths.
    private let measure = { (text: String) in CGFloat(text.count) }
    private let path = "app/Domains/Ai/Providers/OpenAiApi.php"

    /// A typical row: `⎇ main`, the path, `Ln 43, Col 31`, `PHP`, `UTF-8 · LF · 4 spaces`, `● intelephense`;
    /// a save problem's word after the path.
    private func widths(available: CGFloat, save: SaveProblem? = nil) -> StatusBarWidths {
        StatusBarWidths(
            available: available,
            gap: 10,
            copy: 6,
            copyMinimum: 3,
            save: CGFloat(save?.word.count ?? 0),
            caret: 13,
            language: 3,
            format: 21,
            server: 14,
            serverDot: 1
        )
    }

    /// Width of the full row without a save problem: items plus five gaps.
    private var full: CGFloat { 6 + 38 + 13 + 3 + 21 + 14 + 50 }

    @Test("A wide bar shows everything")
    func wide() {
        let fit = StatusBarFit.fit(widths(available: 1000), path: path, measure: measure)
        #expect(fit == StatusBarFit(path: path, copyWidth: 6))
    }

    @Test("The format goes first, then the path is cut in the middle down to the file name")
    func formatThenPath() {
        let noFormat = StatusBarFit.fit(widths(available: full - 1), path: path, measure: measure)
        #expect(!noFormat.showsFormat && noFormat.path == path && noFormat.showsServerName)

        let withoutFormat = full - 21 - 10
        let cut = StatusBarFit.fit(widths(available: withoutFormat - 7), path: path, measure: measure)
        #expect(cut.path == "app/…/Providers/OpenAiApi.php")
        #expect(cut.showsServerName && cut.showsLanguage)

        let name = StatusBarFit.fit(widths(available: withoutFormat - 25), path: path, measure: measure)
        #expect(name.path == "OpenAiApi.php" && name.showsServerName)
    }

    @Test("Then the server keeps its dot, the language hides, the copy is cut")
    func laterSteps() {
        let nameOnly = full - 21 - 10 - (38 - 13)
        let server = StatusBarFit.fit(widths(available: nameOnly - 1), path: path, measure: measure)
        #expect(!server.showsServerName && server.showsLanguage)

        let afterServer = nameOnly - 13
        let language = StatusBarFit.fit(widths(available: afterServer - 1), path: path, measure: measure)
        #expect(!language.showsLanguage && language.copyWidth == 6)

        let afterLanguage = afterServer - 3 - 10
        let copy = StatusBarFit.fit(widths(available: afterLanguage - 2), path: path, measure: measure)
        #expect(copy.copyWidth == 4)
    }

    @Test("The Git log icon and Ln, Col never go; the copy stops at its minimum")
    func neverGives() {
        let fit = StatusBarFit.fit(widths(available: 0), path: path, measure: measure)
        #expect(fit.path == "OpenAiApi.php")
        #expect(!fit.showsFormat && !fit.showsLanguage && !fit.showsServerName)
        #expect(fit.copyWidth == 3)
    }

    @Test("A picture's size, type and bytes stand in for the caret, language and format, and never go")
    func pictureInfo() {
        #expect(
            StatusFileInfo.text(facts: .size(width: 1024, height: 1024), type: "PNG", bytes: 38_000)
                == "1024 × 1024 · PNG · 38 kB"
        )
        #expect(StatusFileInfo.text(facts: .page(3, of: 12), type: "PDF", bytes: 1_200_000) == "Page 3 of 12 · 1.2 MB")
        #expect(StatusFileInfo.text(facts: nil, type: "PNG", bytes: 12_000) == "PNG · 12 kB")
        #expect(
            StatusFileInfo.text(facts: .size(width: 56, height: 40), type: "SVG", bytes: 521)
                == "56 × 40 · SVG · 521 bytes"
        )
        #expect(StatusFileInfo.text(facts: nil, type: "ZIP", bytes: nil) == "ZIP")
        #expect(StatusFileInfo.text(facts: nil, type: nil, bytes: 3_100_000) == "3.1 MB")

        var picture = StatusBarWidths(
            available: 0,
            gap: 10,
            copy: 0,
            copyMinimum: 0,
            save: 0,
            caret: 0,
            language: 0,
            format: 0,
            server: 0,
            serverDot: 0,
            info: 25
        )
        let narrow = StatusBarFit.fit(picture, path: path, measure: measure)
        #expect(narrow.path == "OpenAiApi.php")
        picture.available = 38 + 10 + 25
        #expect(StatusBarFit.fit(picture, path: path, measure: measure).path == path)
    }

    @Test("A video's size and duration stand before its type and bytes; until the player found them, only those")
    func videoInfo() {
        let film = VideoFacts(width: 1920, height: 1080, duration: .seconds(134))
        #expect(
            StatusFileInfo.text(video: film, type: "MP4", bytes: 48_200_000) == "1920 × 1080 · 2:14 · MP4 · 48.2 MB"
        )
        #expect(StatusFileInfo.text(video: nil, type: "MP4", bytes: 48_200_000) == "MP4 · 48.2 MB")
        #expect(StatusFileInfo.text(video: nil, type: "WEBM", bytes: 3_100_000) == "WEBM · 3.1 MB")
    }

    @Test("A workbook's sheet: its rows and columns, the filter's rows of all, before the type and the bytes")
    func spreadsheetInfo() {
        let sheet = SpreadsheetFacts(rows: 10, columns: 5)
        let text = StatusFileInfo.text(spreadsheet: sheet, type: "XLSX", bytes: 84_000)
        #expect(text == "10 rows × 5 cols · XLSX · 84 kB")
        let filtered = SpreadsheetFacts(rows: 10, columns: 5, shownRows: 4)
        #expect(
            StatusFileInfo.text(spreadsheet: filtered, type: "XLSX", bytes: 84_000)
                == "4 of 10 rows × 5 cols · XLSX · 84 kB"
        )
        let empty = SpreadsheetFacts(rows: 0, columns: 0)
        #expect(StatusFileInfo.text(spreadsheet: empty, type: "XLSM", bytes: 84_000) == "0 rows · XLSM · 84 kB")
        #expect(StatusFileInfo.text(spreadsheet: nil, type: "XLSX", bytes: 72_400_000) == "XLSX · 72.4 MB")
        #expect(UnreadableText.typeName(of: "data/report.xltx") == "XLTX")
    }

    @Test("A duration reads m:ss under an hour and h:mm:ss from an hour, to the nearest second")
    func videoClock() {
        #expect(StatusFileInfo.clock(.zero) == "0:00")
        #expect(StatusFileInfo.clock(.milliseconds(4_600)) == "0:05")
        #expect(StatusFileInfo.clock(.seconds(41)) == "0:41")
        #expect(StatusFileInfo.clock(.seconds(605)) == "10:05")
        #expect(StatusFileInfo.clock(.seconds(3599)) == "59:59")
        #expect(StatusFileInfo.clock(.seconds(3600)) == "1:00:00")
        #expect(StatusFileInfo.clock(.seconds(3725)) == "1:02:05")
        #expect(StatusFileInfo.clock(.seconds(36_000)) == "10:00:00")
    }

    @Test("A save problem's word never gives way: the format goes for it")
    func problemKeepsWord() {
        // `Not saved · conflict` is 20 wide, with a gap before it; the format with its gap frees 31.
        let fit = StatusBarFit.fit(widths(available: full, save: .conflict), path: path, measure: measure)
        #expect(!fit.showsFormat && fit.path == path && fit.showsServerName)
    }

    @Test("A path is cut from the folder after the first, down to the file name")
    func shortenings() {
        #expect(
            StatusBarFit.shortenings(of: path) == [
                "app/…/Ai/Providers/OpenAiApi.php", "app/…/Providers/OpenAiApi.php", "app/…/OpenAiApi.php",
                "OpenAiApi.php",
            ]
        )
        #expect(StatusBarFit.shortenings(of: "daemon/conn.py") == ["conn.py"])
        #expect(StatusBarFit.shortenings(of: "README.md").isEmpty)
    }

    @Test("Saved, not saved yet and saving say nothing; a conflict wins; each problem its word in its colour")
    func saveProblems() {
        for state in [EditorDocument.SaveState.saved, .unsaved, .saving] {
            #expect(SaveProblem(state: state, hasConflict: false) == nil)
        }
        #expect(SaveProblem(state: .unsaved, hasConflict: true) == .conflict)
        #expect(SaveProblem(state: .failed("disk full"), hasConflict: true) == .conflict)
        #expect(SaveProblem(state: .failed("disk full"), hasConflict: false) == .failed("disk full"))
        #expect(SaveProblem.conflict.word == "Not saved · conflict")
        #expect(SaveProblem.conflict.color == Theme.Color.statusWaiting)
        #expect(SaveProblem.conflict.toolTip == "Saving is paused until you choose a version in the banner above")
        let failed = SaveProblem.failed("permission denied")
        #expect(failed.word == "Save failed" && failed.color == Theme.Color.statusError)
        #expect(failed.toolTip == "Save failed: permission denied")
        let offline = SaveProblem(state: .offline, hasConflict: false)
        #expect(offline == .offline && offline?.word == "Not saved · offline")
        #expect(offline?.color == Theme.Color.textMuted)
    }

    @Test("The failed-save banner names the file and the reason once")
    func failedSentence() {
        #expect(
            SaveFailedBanner.sentence(name: "conn.py", reason: "permission denied")
                == "Couldn’t save conn.py: permission denied. Your edits are only in this tab."
        )
        #expect(
            SaveFailedBanner.sentence(name: "a.py", reason: "The file couldn’t be saved.")
                == "Couldn’t save a.py: The file couldn’t be saved. Your edits are only in this tab."
        )
    }
}

@Suite("StatusBarFit.shown")
struct StatusBarFitShownTests {
    private func shown(_ path: String, _ width: CGFloat) -> String {
        StatusBarFit.shown(path, width: width) { CGFloat($0.count) }
    }

    @Test("the whole path when it fits, then cut in the middle, then the file name")
    func cuts() {
        #expect(shown("a/b/c/d.md", 10) == "a/b/c/d.md")
        #expect(shown("a/b/c/d.md", 8) == "a/…/d.md")
        #expect(shown("a/b/c/d.md", 1) == "d.md")
    }
}
