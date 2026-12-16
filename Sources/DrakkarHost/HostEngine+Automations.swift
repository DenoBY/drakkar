import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

    /// Tells the subscribers of `automations`, `runs`, `inbox` and `automationRequests` of each change of their folders, whoever made it:
    /// a call, this machine's scheduler, or another program on the same folder, such as the Mac's background one.
    ///
    /// An event's key is empty and its payload `null`: a subscriber reads the topic again. The folders are watched by
    /// the parts' own watcher, else by `machine`'s.
    nonisolated func followAutomationFiles(_ parts: AutomationRunnerParts, watcher machine: any FolderWatcher) {
        let watcher = parts.watcher ?? machine
        let places = parts.places
        let topics: [(EventTopic, URL)] = [
            (.automations, places.root), (.runs, places.runs), (.inbox, places.inbox),
            (.automationRequests, places.requests),
        ]
        for (topic, folder) in topics {
            // A folder that is not there yet is not watched: it is made before anything is written in it.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let changes = watcher.changes(under: folder, latency: Self.automationFilesLatency)
            // FSEvents reports real paths, and the data folder may sit behind a link.
            let real = URL(
                filePath: DiskFiles.realPath(folder.path(percentEncoded: false)),
                directoryHint: .isDirectory
            )
            background.follow { [weak self] in
                for await events in changes {
                    guard let self else { return }
                    guard events.contains(where: { Self.matters($0, of: topic, under: real) }) else { continue }
                    await publish(topic, key: "", .folderChanged)
                }
            }
        }
    }

    /// True for a change a subscriber shows: not a run's output as it prints, and of the folders only what the
    /// store reads, as its own watch tells (`data/` and the like are not).
    nonisolated static func matters(_ event: FileEvent, of topic: EventTopic, under folder: URL) -> Bool {
        switch topic {
        case .automations: AutomationFolderReader.matters(event, underRoot: folder.path(percentEncoded: false))
        case .runs: !event.path.hasSuffix("/" + AutomationRunStore.outputName)
        default: true
        }
    }
}
