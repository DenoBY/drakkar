import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// Carries an image or files pasted or dropped on the pane of a server's session to the session's folder there, and
/// pastes their paths on the server into the terminal: the program there can read neither this Mac's clipboard nor
/// its paths.
///
/// A paste that takes a while shows in the corner of the status bar; one that fails tells why, and pastes nothing.
@MainActor
final class ServerPastes {
    private let store: any TerminalPastesApp
    private let files: any MacFiles
    private static let log = DrakkarLog(.terminal)

    init(store: any TerminalPastesApp, files: any MacFiles) {
        self.store = store
        self.files = files
    }

    /// Uploads `transfer` into the session of `pane`, then pastes the paths into `view`.
    func paste(_ transfer: TerminalTransfer, into view: TerminalView, of pane: PaneModel) {
        let subject: String
        switch transfer {
        case .image: subject = ServerPaste.subject(files: nil)
        case .files(let urls): subject = ServerPaste.subject(files: urls.map(\.lastPathComponent))
        }
        guard let session = pane.serverSession else {
            let reason = "The terminal’s session has ended."
            fail(ServerPasteFailure(title: ServerPaste.failureTitle(subject), reason: reason), in: view)
            return
        }
        let place = place(of: pane)
        let activities = store.activitiesApp
        let activity = activities.activities.begin(
            ServerPaste.uploadingTitle(subject),
            on: place.map(activities.activityMachine(of:)) ?? .thisMac,
            place: place?.project.name,
            by: .user,
            afterQuit: .startsOver
        )
        let files = files
        Task { [weak self, weak view, weak pane] in
            defer { activity.end() }
            let outcome: Result<[String], ServerPasteFailure>
            do throws(ServerPasteFailure) {
                outcome = .success(try await Self.upload(transfer, to: session, subject: subject, files: files))
            } catch {
                activity.failed(with: error)
                outcome = .failure(error)
            }
            // Re-check after await: the pane may have closed, or shows another session now.
            guard let self, let view, let pane, pane.serverSession?.id == session.id else { return }
            switch outcome {
            case .success(let paths): view.pastePaths(paths)
            case .failure(let failure): self.fail(failure, in: view)
            }
        }
    }

    /// The server's place whose tab holds `pane`.
    private func place(of pane: PaneModel) -> ProjectStore? {
        (store.placeStores + store.windowsApp.projects).first { place in
            place.tabs.contains { tab in tab.orderedPanes.contains { $0 === pane } }
        }
    }

    /// Uploads the image or each file in turn, one in memory at a time.
    ///
    /// - Returns: Their paths on the server, in order.
    private static func upload(
        _ transfer: TerminalTransfer,
        to session: ServerSession,
        subject: String,
        files: any MacFiles
    ) async throws(ServerPasteFailure) -> [String] {
        switch transfer {
        case .image(let png):
            let file = ServerPasteFile(name: ServerPaste.imageName(at: Date()), bytes: Array(png))
            return [try await session.upload(file, subject: subject)]
        case .files(let urls):
            try await check(urls, subject: subject, files: files)
            var paths: [String] = []
            for url in urls {
                let file = try await read(url, subject: subject, files: files)
                paths.append(try await session.upload(file, subject: subject))
            }
            return paths
        }
    }

    /// Fails unless every one of `urls` is a file a paste takes, before any of them goes up.
    @concurrent
    nonisolated private static func check(_ urls: [URL], subject: String, files: any MacFiles)
        async throws(ServerPasteFailure)
    {
        for url in urls {
            let name = url.lastPathComponent
            let item: MacFileItem
            do {
                item = try files.item(at: url, followingLinks: false)
            } catch {
                throw unreadable(name, subject: subject)
            }
            let refusal = ServerPaste.refusal(of: name, size: item.size, isFolder: item.isFolder)
            if let refusal { throw ServerPasteFailure(title: ServerPaste.failureTitle(subject), reason: refusal) }
        }
    }

    @concurrent
    nonisolated private static func read(_ url: URL, subject: String, files: any MacFiles)
        async throws(ServerPasteFailure) -> ServerPasteFile
    {
        let name = url.lastPathComponent
        do {
            let data = try files.contents(of: url)
            // The file may have grown since the check.
            if let refusal = ServerPaste.refusal(of: name, size: data.count, isFolder: false) {
                throw ServerPasteFailure(title: ServerPaste.failureTitle(subject), reason: refusal)
            }
            return ServerPasteFile(name: name, bytes: Array(data))
        } catch let failure as ServerPasteFailure {
            throw failure
        } catch {
            throw unreadable(name, subject: subject)
        }
    }

    nonisolated private static func unreadable(_ name: String, subject: String) -> ServerPasteFailure {
        ServerPasteFailure(title: ServerPaste.failureTitle(subject), reason: "\(name) can’t be read on this Mac.")
    }

    private func fail(_ failure: ServerPasteFailure, in view: TerminalView) {
        Self.log.error("A paste on a server's terminal failed", detail: failure.reason)
        let content = NoticeContent.message(NoticeMessage(.error, title: failure.title, detail: failure.reason))
        if let stack = NoticeStack.of(view.window) {
            stack.post(content, category: nil)
        } else {
            store.noticeCenter.post(content, category: nil, in: store.appNoticeWindow)
        }
    }
}
