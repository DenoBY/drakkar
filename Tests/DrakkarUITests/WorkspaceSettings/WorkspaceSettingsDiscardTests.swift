import AppKit
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: Cancel, Esc and closing the window ask before edits are dropped", .hangGuard)
struct WorkspaceSettingsDiscardTests {
    /// Opens the card of the project of `bench` over a window and waits until it is on screen.
    private func openCard(of bench: BenchProject) async throws -> (WorkspaceSettingsSheet, OverlayHost) {
        let window = OffscreenWindow(size: NSSize(width: 1200, height: 900))
        let sheet = WorkspaceSettingsSheet(project: bench.store, askAgent: { _ in })
        sheet.show(in: window)
        let host = try #require(OverlayHost.of(window))
        #expect(await eventually { host.isPresenting && !sheet.isAboutToAppear })
        return (sheet, host)
    }

    @Test("Without edits Cancel closes the card at once")
    func cancelWithoutEdits() async throws {
        let bench = try BenchProject(name: "shop")
        defer { bench.remove() }
        let (sheet, host) = try await openCard(of: bench)
        #expect(!sheet.form.hasEdits)
        sheet.cancel()
        #expect(sheet.discardQuestion == nil)
        #expect(!host.isPresenting)
        #expect(await sheet.mayCloseWindow())
    }

    @Test("With an edit Cancel asks Discard changes?; Keep editing leaves the card with the edit, Discard closes it")
    func cancelWithEdits() async throws {
        let bench = try BenchProject(name: "shop")
        defer { bench.remove() }
        let (sheet, host) = try await openCard(of: bench)
        sheet.form.setup = "npm ci"
        #expect(sheet.form.hasEdits)

        sheet.cancel()
        let question = try #require(sheet.discardQuestion)
        #expect(host.topmost === question)
        #expect(question.hintText == "⌘↵ discard · Esc keep editing")
        let line = WorkspaceSettingsForm.discardLine(project: "shop")
        #expect(line == "Your edits to Workspace settings of shop aren't saved.")

        // Esc in the question: Keep editing.
        question.onCancel?()
        #expect(sheet.discardQuestion == nil)
        #expect(host.isPresenting && host.topmost !== question)
        #expect(sheet.form.setup == "npm ci")

        sheet.cancel()
        let again = try #require(sheet.discardQuestion)
        // ⌘↵: Discard.
        again.onDefault?()
        #expect(sheet.discardQuestion == nil)
        #expect(!host.isPresenting)
        #expect(bench.store.settings.snapshot().setup == nil)
    }

    @Test("With an edit the window asks before it closes: Keep editing keeps it, Discard lets it close")
    func windowCloseWithEdits() async throws {
        let bench = try BenchProject(name: "shop")
        defer { bench.remove() }
        let (sheet, host) = try await openCard(of: bench)
        sheet.form.teardown = "make down"

        let kept = Task { await sheet.mayCloseWindow() }
        #expect(await eventually { sheet.discardQuestion != nil })
        sheet.answerDiscard(false)
        #expect(await kept.value == false)
        #expect(host.isPresenting)
        #expect(sheet.form.teardown == "make down")

        let closes = Task { await sheet.mayCloseWindow() }
        #expect(await eventually { sheet.discardQuestion != nil })
        sheet.answerDiscard(true)
        #expect(await closes.value)
        // The window closing takes the card with it, unsaved and without asking again.
        host.window?.close()
        #expect(sheet.discardQuestion == nil)
        #expect(!host.isPresenting)
        #expect(bench.store.settings.snapshot().teardown == nil)
    }

    @Test("A quit asks the card with edits first: Keep editing stays, the quit not asked; Discard goes on to it")
    func quitWithEdits() async throws {
        let bench = try BenchProject(name: "shop")
        defer { bench.remove() }
        let (sheet, host) = try await openCard(of: bench)
        sheet.form.setup = "npm ci"
        var confirmed = 0
        var answers: [Bool] = []
        // The quit's own question, as Quit Drakkar? while an agent works: asked, its answer later.
        let confirm: (@escaping (Bool) -> Void) -> QuitDecision = { _ in
            confirmed += 1
            return .asking
        }
        let question: () async -> Bool = { [weak sheet] in await sheet?.mayCloseWindow() ?? true }

        let kept = QuitConfirmation.confirm(asking: [question], then: confirm) { answers.append($0) }
        #expect(kept == .asking)
        #expect(await eventually { sheet.discardQuestion != nil })
        #expect(confirmed == 0)
        sheet.answerDiscard(false)
        #expect(await eventually { answers == [false] })
        #expect(confirmed == 0)
        #expect(host.isPresenting)
        #expect(sheet.form.setup == "npm ci")

        let discarded = QuitConfirmation.confirm(asking: [question], then: confirm) { answers.append($0) }
        #expect(discarded == .asking)
        #expect(await eventually { sheet.discardQuestion != nil })
        sheet.answerDiscard(true)
        #expect(await eventually { confirmed == 1 })
        #expect(answers == [false])
    }

    @Test("A quit without a card with edits asks only its own question, and at once")
    func quitWithoutEdits() async {
        var answers: [Bool] = []
        let decision = QuitConfirmation.confirm(asking: [], then: { _ in .quit }, { answers.append($0) })
        #expect(decision == .quit)
        #expect(answers.isEmpty)
        // A question answered Discard hands the quit's own decision on as an answer.
        let goes = QuitConfirmation.confirm(asking: [{ true }], then: { _ in .quit }, { answers.append($0) })
        #expect(goes == .asking)
        #expect(await eventually { answers == [true] })
    }
}
