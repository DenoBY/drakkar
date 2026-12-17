import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// A change of a task the backlog refuses, told in the Backlog's window.
@MainActor
@Suite("A refused change of a Backlog task")
struct BacklogRefusalTests {
    /// The Backlog of a real project with two tasks, in a window with its notices.
    private struct Bench {
        let folder: BenchProject
        /// Held here: the project's link to it is weak.
        let app: AppStore
        let controller: BacklogController
        let place: NoticeWindow
        /// Held here: the window's link to it is weak.
        let notices: NoticeStack

        var backlog: BacklogStore? { controller.backlog }

        /// The messages the window's stack shows.
        var messages: [NoticeMessage] {
            app.noticeCenter.stack(in: place).compactMap { notice in
                if case .message(let message) = notice.content { message } else { nil }
            }
        }

        init() async throws {
            folder = try BenchProject(name: "refusal")
            let project = folder.store
            app = AppStore(services: project.services, thisMac: .inProcess(), commandShortcut: Keymap.keys(ofNamed:in:))
            project.app = app
            let backlog = try #require(project.rootBacklog)
            await backlog.load()
            try backlog.add(title: "Task 1")
            try backlog.add(title: "Task 2")
            controller = BacklogController(project: project, hooks: nil)
            let window = OffscreenWindow(size: NSSize(width: 1000, height: 600))
            window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
            controller.window = window
            place = .project(UUID())
            let presenter = NoticePresenter(store: app, hooks: nil, window: window)
            notices = NoticeStack(store: app, window: window, place: place, presenter: presenter)
        }
    }

    @Test("Saving the edit of a task gone from the backlog keeps the edit open and says why in the window")
    func saveOfGoneTask() async throws {
        let bench = try await Bench()
        defer { bench.folder.remove() }
        bench.controller.beginEdit(9)

        #expect(!bench.controller.save(9, title: "Renamed", body: ""))

        #expect(bench.controller.screen.editing == 9)
        #expect(
            bench.messages == [
                NoticeMessage(
                    .error,
                    title: "Couldn\u{2019}t save the task",
                    detail: "Task #9 is no longer in the backlog."
                )
            ]
        )
    }

    @Test("A label set on several tasks, one gone, labels the others and tells the refusal once")
    func labelOfGoneTask() async throws {
        let bench = try await Bench()
        defer { bench.folder.remove() }

        bench.controller.setLabel(.bug, of: [1, 9, 2])

        #expect(bench.backlog?.tasks.map(\.label) == [.bug, .bug])
        #expect(
            bench.messages == [
                NoticeMessage(
                    .error,
                    title: "Couldn\u{2019}t label the task",
                    detail: "Task #9 is no longer in the backlog."
                )
            ]
        )
    }
}
