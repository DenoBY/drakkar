import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Update project's window")
struct UpdateDialogTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @Test("Update all projects' question gets no answer once its window closes: the update goes on without it")
    func divergedQuestionEndsWithItsWindow() async {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        var answered = 0
        let mode: UpdateMode? = await withCheckedContinuation { continuation in
            let answer = DivergedAnswer(continuation) { answered += 1 }
            let windowClose = WindowCloseWatch(window) { answer.give(nil) }
            window.close()
            answer.give(.rebase)
            windowClose.stop()
        }
        #expect(mode == nil)
        #expect(answered == 1)
    }

    @Test("Over a slow link to the host, ⌥⌘T's read opens the window on the branch, its upstream and the counts")
    func slowHostReadFillsTheWindow() async throws {
        let project = try BenchProject(name: "shop", runner: SlowRunner(), throughHost: true)
        defer { project.remove() }
        let remote = project.base.appending(path: "origin.git", directoryHint: .isDirectory).path(percentEncoded: false)
        let other = project.base.appending(path: "other", directoryHint: .isDirectory).path(percentEncoded: false)
        try await project.run(["init", "-q", "--bare", "-b", "main", remote])
        try await project.run(["init", "-q", "-b", "main"])
        try await project.run(["commit", "-q", "--allow-empty", "-m", "start"])
        try await project.run(["remote", "add", "origin", remote])
        try await project.run(["push", "-q", "-u", "origin", "main"])
        try await project.run(["clone", "-q", remote, other])
        try await project.run(["-C", other, "commit", "-q", "--allow-empty", "-m", "theirs"])
        try await project.run(["-C", other, "push", "-q", "origin", "main"])
        try await project.run(["commit", "-q", "--allow-empty", "-m", "mine"])
        await project.store.refreshGit()

        let store = UpdateStore(project: project.store, details: project.git)
        #expect(await store.start() == .diverged)
        let dialog = UpdateDialog.make(store: store, onUpdate: {}, onCancel: {})
        let texts = descendants(of: dialog).compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(texts.contains("main"))
        #expect(texts.contains("origin/main"))
        #expect(texts.contains("↓1 incoming · ↑1 yours"))
        let buttons = descendants(of: dialog).compactMap { $0 as? ChromeButton }
        let update = try #require(buttons.first { $0.title == "Update" })
        #expect(update.isEnabled)
    }

    @Test("Update all projects asks once for the diverged projects, naming them, and the card picked is the choice")
    func divergedProjectsQuestion() throws {
        let question = DivergedUpdate(projects: ["api", "web"], mode: .merge)
        let dialog = UpdateDialog.make(question: question, onUpdate: {}, onCancel: {})
        let texts = descendants(of: dialog).compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(texts.contains("Update all projects"))
        #expect(texts.contains("In 2 projects the branch has diverged: api, web"))
        let cards = descendants(of: dialog).filter { $0.accessibilityRole() == .radioButton }
        let rebase = try #require(cards.first { $0.accessibilityLabel() == "Rebase" })
        #expect(rebase.accessibilityPerformPress())
        #expect(question.mode == .rebase)
    }
}

/// The system runner, each process 150 ms late as over a server's link.
private nonisolated struct SlowRunner: ProcessRunner {
    private let inner = SystemProcessRunner()

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        try await Task.sleep(for: .milliseconds(150))
        return try await inner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        inner.stream(request)
    }
}
