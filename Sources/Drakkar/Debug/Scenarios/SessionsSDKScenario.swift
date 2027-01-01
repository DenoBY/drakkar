#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum SessionsSDKScenario {
    private static let tool = SessionsScenario.Session(
        id: "3d2c1b0a-9f8e-4d7c-8b6a-5f4e3d2c1b0a",
        prompt: "Write a commit message",
        reply: "Add the cart page",
        minutesAgo: 25,
        entrypoint: "sdk-cli"
    )

    static let scenario = Scenario(
        block: .sessions,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Sessions/SessionTypes.swift",
            "Sources/DrakkarState/Sessions/SessionList.swift",
            "Sources/DrakkarState/Sessions/SessionsStore.swift",
            "Sources/DrakkarUI/Sessions/SessionFiltersBar.swift",
            "Sources/DrakkarUI/Sessions/SessionListScreen.swift",
        ),
        summary:
            "Sessions: an sdk session is listed by its date; Sessions › Without sdk hides it, and Clear filters keeps it "
            + "hidden; × brings it back; Only sdk lists it alone until Esc"
    ) { s in
        let repo = try await s.prepare("Make shop, two sessions of it and one a tool started through the SDK") {
            let repo = try await s.disk.makeRepository("shop")
            try SessionsScenario.write(
                [SessionsScenario.login, tool, SessionsScenario.cart],
                of: repo,
                home: s.root.home
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let everything = [SessionsScenario.cart.prompt, tool.prompt, SessionsScenario.login.prompt]
        let withoutTool = [SessionsScenario.cart.prompt, SessionsScenario.login.prompt]

        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .sessions, "the mode")
            try requireList(everything, count: "3 of 3", status: "3 sessions · 0 live", in: window, s: s)
        }

        try await s.step("Click the Sessions chip") {
            try s.user.press(try s.ui.filterChip("Sessions", in: window))
        } expect: {
            _ = try s.ui.menuItem("All sessions", in: window)
            _ = try s.ui.menuItem("Without sdk", in: window)
            _ = try s.ui.menuItem("Only sdk", in: window)
        }
        await s.shot("menu", of: window)

        try await s.step("Choose Without sdk") {
            try s.user.press(try s.ui.menuItem("Without sdk", in: window))
        } expect: {
            try requireList(withoutTool, count: "2 of 2", status: "2 sessions · 0 live", in: window, s: s)
        }
        await s.shot("without-sdk", of: window)

        try await s.step("Press ⌘F and type “commit”, a word of the hidden session") {
            try s.user.press("f", .command, in: window)
            s.user.type("commit", in: window)
        } expect: {
            _ = try s.ui.label("Searched 2 sessions, sdk sessions hidden", in: window)
        }
        await s.shot("none-match", of: window)

        try await s.step("Click Clear filters") {
            try s.user.press(try s.ui.button("Clear filters", in: window))
        } expect: {
            try requireList(withoutTool, count: "2 of 2", status: "2 sessions · 0 live", in: window, s: s)
        }

        try await s.step("Click × of the Sessions chip") {
            let chip = try s.ui.filterChip("Sessions", in: window)
            let clear = UIProbe.subtree(chip).first { $0 is ChromeButton && !$0.isHiddenOrHasHiddenAncestor }
            try s.user.press(try s.found(clear, "the chip's ×"))
        } expect: {
            try requireList(everything, count: "3 of 3", status: "3 sessions · 0 live", in: window, s: s)
        }

        try await s.step("Click the Sessions chip") {
            try s.user.press(try s.ui.filterChip("Sessions", in: window))
        } expect: {
            _ = try s.ui.menuItem("Only sdk", in: window)
        }

        try await s.step("Choose Only sdk") {
            try s.user.press(try s.ui.menuItem("Only sdk", in: window))
        } expect: {
            try requireList([tool.prompt], count: "1 of 3", status: "3 sessions · 0 live", in: window, s: s)
        }
        await s.shot("only-sdk", of: window)

        try await s.step("Click the row and press Esc") {
            try s.user.press(try s.ui.drawnRow(tool.prompt, inListLabeled: "Sessions", in: window))
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try requireList(everything, count: "3 of 3", status: "3 sessions · 0 live", in: window, s: s)
        }
    }

    private static func requireList(
        _ titles: [String],
        count: String,
        status: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let rows = try s.found(s.ui.drawnRows(inListLabeled: "Sessions", in: window), "the list of sessions")
        try ScenarioCheckFailure.requireEqual(rows.map(\.name), titles, "the sessions listed")
        _ = try s.ui.label(count, in: window)
        _ = try s.ui.label(status, in: window)
    }
}
#endif
