import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// A scan whose `lsp.json` cannot be created.
private struct UnwritableUserConfig: LanguageServerScanning {
    let userConfigPath = "/nowhere/lsp.json"
    func scan() async -> LanguageServerScan { LanguageServerScan(entries: [], found: [:], homeDirectory: "/") }
    func createUserConfigIfMissing() async throws { throw CocoaError(.fileWriteNoPermission) }
}

/// Settings › Languages.
@MainActor
@Suite("Settings › Languages", .hangGuard)
struct LanguagesPageTests {
    @Test("An lsp.json that cannot be created is told in the Settings window")
    func userConfigNotCreated() async throws {
        let bench = try BenchProject(name: "languages-page")
        defer { bench.remove() }
        let app = AppStore(
            services: bench.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        let model = SettingsModel(
            app: app,
            updates: AppUpdates(updater: NoUpdates(), currentVersion: "0.1.0", app: app),
            languages: LanguageServersStore(scanner: UnwritableUserConfig()),
            settingsPath: "~/settings.json",
            actions: .quiet()
        )
        let window = OffscreenWindow(size: NSSize(width: 900, height: 700))
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        model.window = window
        let presenter = NoticePresenter(store: app, hooks: nil, window: window)
        let notices = NoticeStack(store: app, window: window, place: .settings, presenter: presenter)

        model.openUserConfig()

        let expected = NoticeMessage(
            .error,
            title: "Couldn\u{2019}t create lsp.json",
            detail: "Permission denied"
        )
        #expect(
            await eventually {
                app.noticeCenter.stack(in: notices.place).contains { $0.content == .message(expected) }
            }
        )
    }
}
