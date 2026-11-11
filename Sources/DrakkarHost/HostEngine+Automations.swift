import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The machine's automations on the engine.
extension HostEngine {
    /// How long the files of automations stay quiet before their change is told.
    static let automationFilesLatency = Duration.milliseconds(300)

    /// What a scheduler of this machine tells the engine: its runs keep the machine awake, and what they leave goes to
    /// the journal of notices.
    package nonisolated var automationNews: AutomationRunnerNews {
        AutomationRunnerNews(
            running: { [weak self] run, isRunning in
                await self?.automationRun(run.uuidString.lowercased(), running: isRunning)
            },
            post: { [weak self] notice in await self?.post(notice) },
            dismiss: { [weak self] subject in await self?.dismissNotice(subject: subject) }
        )
    }

    /// Tells the subscribers of `automations`, `runs` and `inbox` of each change of their folders, whoever made it:
    /// a call, this machine's scheduler, or another program on the same folder, such as the Mac's background one.
    ///
    /// An event's key is empty and its payload `null`: a subscriber reads the topic again.
    nonisolated func followAutomationFiles(_ parts: AutomationRunnerParts, watcher: any FolderWatcher) {
        let places = parts.places
        let topics: [(EventTopic, URL)] = [(.automations, places.root), (.runs, places.runs), (.inbox, places.inbox)]
        for (topic, folder) in topics {
            // A folder that is not there yet is not watched: it is made before anything is written in it.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let changes = watcher.changes(under: folder, latency: Self.automationFilesLatency)
            Task { [weak self] in
                for await _ in changes {
                    guard let self else { return }
                    await publish(topic, key: "", kind: "changed")
                }
            }
        }
    }
}
