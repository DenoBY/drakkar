import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import SwiftUI
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Settings › the search covers what the pages draw")
struct SettingsCatalogPagesTests {
    private struct DrawnPage {
        let entries: [SettingsEntry]
        let window: OffscreenWindow
        let bench: BenchProject

        init(_ page: SettingsPage, awake: AwakeNow? = nil) throws {
            bench = try BenchProject(name: "settings-catalog-\(page.rawValue)")
            let app = AppStore(
                services: bench.store.services,
                thisMac: .inProcess(),
                commandShortcut: Keymap.keys(ofNamed:in:)
            )
            let model = SettingsModel(
                app: app,
                updates: AppUpdates(updater: NoUpdates(), currentVersion: "0.1.0", app: app),
                languages: LanguageServersStore(scanner: NoLanguageServers()),
                settingsPath: "~/settings.json",
                actions: .quiet()
            )
            model.show(page)
            model.awake = awake
            entries = SettingsCatalog.entries(flowAgents: [.claude])
            let view = NSHostingView(rootView: SettingsRootView(model: model))
            // Tall enough for the longest page: a row under the fold has no element yet.
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: 2400)
            window = OffscreenWindow(size: view.frame.size, styleMask: [.borderless])
            window.contentView = view
            // As VoiceOver asks: a hosting view builds its accessibility tree only then.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: NSNumber(value: true),
                with: "AXEnhancedUserInterface" as NSString
            )
        }

        /// What VoiceOver reads of every switch and checkbox drawn: the controls whose value is `on` or `off`.
        var switches: [String] {
            window.contentView?.layoutSubtreeIfNeeded()
            var queue: [AnyObject] = window.contentView.map { [$0] } ?? []
            var seen = Set<ObjectIdentifier>()
            var labels: [String] = []
            while !queue.isEmpty {
                let object = queue.removeFirst()
                guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
                let value =
                    (object as? NSObject)?.perform(NSSelectorFromString("accessibilityValue"))?
                    .takeUnretainedValue() as? String
                if value == "on" || value == "off", let label = object.accessibilityLabel?() ?? nil {
                    labels.append(label)
                }
                queue += ((object.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
            }
            return labels
        }
    }

    @Test("Every switch a page draws is found on that page by the words it shows")
    func switchesAreFound() throws {
        // Machines is drawn from the machines' model, which only a connection makes.
        for page in SettingsPage.allCases where page != .machines {
            let drawn = try DrawnPage(page)
            for label in drawn.switches {
                // A switch of a table is read as `row: column`.
                let query = label.replacing(":", with: " ")
                #expect(
                    SettingsCatalog.matches(query, in: drawn.entries).contains { $0.page == page },
                    "“\(label)” on \(page.title)"
                )
            }
        }
    }

    @Test("On battery too is there only on a Mac with a battery, and the search finds it", arguments: [true, false])
    func onBattery(hasBattery: Bool) throws {
        let drawn = try DrawnPage(.general, awake: AwakeNow(holding: false, agents: 0, hasBattery: hasBattery))
        #expect(drawn.switches.contains("On battery too") == hasBattery)
        let found = SettingsCatalog.matches("on battery too", in: drawn.entries)
        #expect(found.map(\.id) == [SettingsKey.sleep.rawValue])
    }

    @Test("A page draws the sentence of each of its switches as the catalog has it")
    func sentencesAreDrawn() throws {
        for page in [SettingsPage.general, .terminal, .notifications, .git, .keymap] {
            let switches = try DrawnPage(page).switches
            let sentences = SettingsKey.allCases.map(\.entry).filter { $0.page == page }.compactMap(\.sentence)
            #expect(!sentences.isEmpty)
            for sentence in sentences {
                #expect(switches.contains(sentence), "“\(sentence)” on \(page.title)")
            }
        }
    }

    @Test("Each heading of the pages has a row the search finds under it")
    func headings() {
        let used = Set(SettingsKey.allCases.compactMap(\.entry.group))
        for heading in SettingsHeading.allCases where heading != .oneProject {
            #expect(used.contains(heading.rawValue), "\(heading)")
        }
    }
}
