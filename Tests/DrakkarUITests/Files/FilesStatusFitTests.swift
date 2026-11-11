import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Files status bar")
struct FilesStatusFitTests {
    /// Every character 1 point wide, so widths read as lengths.
    private let measure = { (text: String) in CGFloat(text.count) }
    private let path = "app/Domains/Ai/Providers/OpenAiApi.php"

    /// A typical row: `⎇ main`, the path, `+8 −1`, `● Saved`, `Ln 43, Col 31`, `PHP`,
    /// `UTF-8 · LF · 4 spaces`, `● intelephense`.
    private func widths(available: CGFloat, save: SaveIndicator = .saved) -> StatusBarWidths {
        StatusBarWidths(
            available: available,
            gap: 10,
            copy: 6,
            copyMinimum: 3,
            stat: 5,
            saveDot: 1,
            saveWord: CGFloat(save.word.count + 1),
            saveWordFolds: save.foldsToDot,
            caret: 13,
            language: 3,
            format: 21,
            server: 14,
            serverDot: 1
        )
    }

    /// Width of the full row: items plus seven gaps.
    private var full: CGFloat { 6 + 38 + 5 + 7 + 13 + 3 + 21 + 14 + 70 }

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
        #expect(cut.showsServerName && cut.showsSaveWord && cut.showsLanguage)

        let name = StatusBarFit.fit(widths(available: withoutFormat - 25), path: path, measure: measure)
        #expect(name.path == "OpenAiApi.php" && name.showsServerName)
    }

    @Test("Then the server keeps its dot, Saved its dot, the language hides, the copy is cut")
    func laterSteps() {
        let nameOnly = full - 21 - 10 - (38 - 13)
        let server = StatusBarFit.fit(widths(available: nameOnly - 1), path: path, measure: measure)
        #expect(!server.showsServerName && server.showsSaveWord && server.showsLanguage)

        let afterServer = nameOnly - 13
        let save = StatusBarFit.fit(widths(available: afterServer - 1), path: path, measure: measure)
        #expect(!save.showsSaveWord && save.showsLanguage)

        let afterSave = afterServer - 6
        let language = StatusBarFit.fit(widths(available: afterSave - 1), path: path, measure: measure)
        #expect(!language.showsLanguage && language.copyWidth == 6)

        let afterLanguage = afterSave - 3 - 10
        let copy = StatusBarFit.fit(widths(available: afterLanguage - 2), path: path, measure: measure)
        #expect(copy.copyWidth == 4)
    }

    @Test("The Git log icon, +N −M, the save dot and Ln, Col never go; the copy stops at its minimum")
    func neverGives() {
        let fit = StatusBarFit.fit(widths(available: 0), path: path, measure: measure)
        #expect(fit.path == "OpenAiApi.php")
        #expect(!fit.showsFormat && !fit.showsLanguage && !fit.showsServerName && !fit.showsSaveWord)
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
            stat: 0,
            saveDot: 0,
            saveWord: 0,
            saveWordFolds: true,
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

    @Test("A conflict or a failed save keeps its word in a narrow window")
    func failureKeepsWord() {
        for save in [SaveIndicator.conflict, .failed("permission denied")] {
            let fit = StatusBarFit.fit(widths(available: 0, save: save), path: path, measure: measure)
            #expect(fit.showsSaveWord)
            #expect(!fit.showsLanguage)
        }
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

    @Test("Save states: a conflict wins; Saved and Not saved fold to a dot, a failure keeps its word in red")
    func saveStates() {
        #expect(SaveIndicator(state: .saved, hasConflict: false) == .saved)
        #expect(SaveIndicator(state: .unsaved, hasConflict: false) == .notSaved)
        #expect(SaveIndicator(state: .saving, hasConflict: false) == .saving)
        #expect(SaveIndicator(state: .failed("disk full"), hasConflict: true) == .conflict)
        #expect(SaveIndicator(state: .failed("disk full"), hasConflict: false) == .failed("disk full"))
        #expect(SaveIndicator.saved.word == "Saved" && SaveIndicator.saved.dot == .done)
        #expect(SaveIndicator.notSaved.word == "Not saved" && SaveIndicator.notSaved.dot == .idle)
        #expect(SaveIndicator.saving.word == "Saving…" && SaveIndicator.saving.foldsToDot)
        #expect(SaveIndicator.conflict.word == "Not saved · conflict" && !SaveIndicator.conflict.foldsToDot)
        #expect(SaveIndicator.conflict.color == Theme.Color.statusWaiting)
        let failed = SaveIndicator.failed("disk full")
        #expect(failed.word == "Save failed" && failed.color == Theme.Color.statusError && !failed.foldsToDot)
        #expect(failed.toolTip.contains("disk full"))
        // A server that does not answer: the edit waits, in yellow, its word kept.
        let offline = SaveIndicator(state: .offline, hasConflict: false)
        #expect(offline == .offline && offline.word == "Not saved · offline" && offline.dot == .waiting)
        #expect(!offline.foldsToDot && offline.color == Theme.Color.textMuted)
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
