import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A watcher whose streams the test feeds, by the folder they watch.
final class FeedableWatcher: FileWatcher {
    let streams = Mutex<[String: AsyncStream<[FileEvent]>.Continuation]>([:])

    var watched: Set<String> {
        streams.withLock { Set($0.keys) }
    }

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        let path = root.path(percentEncoded: false)
        return AsyncStream { continuation in
            streams.withLock { $0[path] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.streams.withLock { _ = $0.removeValue(forKey: path) }
            }
        }
    }

    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        AsyncThrowingStream { _ in }
    }

    func send(_ events: [FileEvent], under root: URL) {
        streams.withLock { $0[root.path(percentEncoded: false)] }?.yield(events)
    }
}

@MainActor
@Suite("Files store watching")
struct FilesWatchTests {
    let watcher = FeedableWatcher()
    let files = FakeProjectFiles()

    @Test("A workspace outside the project folder gets its own stream: an agent's edit there reloads the tab")
    func workspaceOutsideRoot() async {
        let harness = Harness(fileWatcher: watcher)
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let copy = URL(filePath: "/home/.drakkar/worktrees/\(UUID().uuidString)/ws-1/", directoryHint: .isDirectory)
        let workspace = WorkspaceModel(path: copy, isMain: false, branch: "ws-1", folderName: "ws-1")
        project.workspaces.append(workspace)
        let file = copy.appending(path: "app.py")
        files.put(file, "base\n")
        store.start()
        let copyKey = copy.path(percentEncoded: false)
        #expect(await eventually { watcher.watched.contains(copyKey) })
        let document = store.open("app.py", in: copy)
        #expect(await eventually { document.content == .text })
        files.put(file, "agent\n")
        watcher.send([FileEvent(path: file.path(percentEncoded: false), flags: .modified)], under: copy)
        #expect(await eventually { document.buffer == "agent\n" })
        project.workspaces.removeAll { $0 === workspace }
        #expect(await eventually { !watcher.watched.contains(copyKey) })
    }
}
