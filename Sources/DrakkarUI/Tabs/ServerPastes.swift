import AppKit
import DrakkarState
import DrakkarTerminal
import os

/// Carries an image or files pasted or dropped on the pane of a server's session to the session's folder there, and
/// pastes their paths on the server into the terminal: the program there can read neither this Mac's clipboard nor
/// its paths.
///
/// A paste that takes a while tells so in a notice; one that fails tells why, and pastes nothing.
@MainActor
final class ServerPastes {
    private let store: AppStore
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    init(store: AppStore) {
        self.store = store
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
            fail(ServerPasteFailure(title: ServerPaste.failureTitle(subject), reason: reason), running: nil, in: view)
            return
        }
        Task { [weak self, weak view, weak pane] in
            guard let self else { return }
            let shown = Task { () -> UUID? in
                guard (try? await Task.sleep(for: ServerPaste.quietTime)) != nil, let view else { return nil }
                let working = NoticeMessage(.working, title: ServerPaste.uploadingTitle(subject))
                return self.post(.message(working), lifetime: .whileRunning, in: view)
            }
            let outcome: Result<[String], ServerPasteFailure>
            do throws(ServerPasteFailure) {
                outcome = .success(try await Self.upload(transfer, to: session, subject: subject))
            } catch {
                outcome = .failure(error)
            }
            shown.cancel()
            let running = await shown.value
            // Re-check after await: the pane may have closed, or shows another session now.
            guard let view, let pane, pane.serverSession?.id == session.id else {
                if let running { self.store.noticeCenter.dismiss(running, reason: .replaced) }
                return
            }
            self.finish(outcome, running: running, in: view)
        }
    }

    /// Pastes the paths that went up into `view`, or tells why they did not, in place of the notice `running`.
    private func finish(_ outcome: Result<[String], ServerPasteFailure>, running: UUID?, in view: TerminalView) {
        switch outcome {
        case .success(let paths):
            if let running { store.noticeCenter.dismiss(running, reason: .replaced) }
            view.pastePaths(paths)
        case .failure(let failure):
            fail(failure, running: running, in: view)
        }
    }

    /// Uploads the image or each file in turn, one in memory at a time.
    ///
    /// - Returns: Their paths on the server, in order.
    private static func upload(_ transfer: TerminalTransfer, to session: ServerSession, subject: String)
        async throws(ServerPasteFailure) -> [String]
    {
        switch transfer {
        case .image(let png):
            let file = ServerPasteFile(name: ServerPaste.imageName(at: Date()), bytes: Array(png))
            return [try await session.upload(file, subject: subject)]
        case .files(let urls):
            try await check(urls, subject: subject)
            var paths: [String] = []
            for url in urls {
                let file = try await read(url, subject: subject)
                paths.append(try await session.upload(file, subject: subject))
            }
            return paths
        }
    }

    /// Fails unless every one of `urls` is a file a paste takes, before any of them goes up.
    @concurrent
    nonisolated private static func check(_ urls: [URL], subject: String) async throws(ServerPasteFailure) {
        for url in urls {
            let name = url.lastPathComponent
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            } catch {
                throw unreadable(name, subject: subject)
            }
            let refusal = ServerPaste.refusal(
                of: name,
                size: values.fileSize ?? 0,
                isFolder: values.isDirectory ?? false
            )
            if let refusal { throw ServerPasteFailure(title: ServerPaste.failureTitle(subject), reason: refusal) }
        }
    }

    @concurrent
    nonisolated private static func read(_ url: URL, subject: String) async throws(ServerPasteFailure)
        -> ServerPasteFile
    {
        let name = url.lastPathComponent
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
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

    private func fail(_ failure: ServerPasteFailure, running: UUID?, in view: TerminalView) {
        Self.log.error("A paste on a server's terminal failed: \(failure.reason, privacy: .private)")
        let content = NoticeContent.message(NoticeMessage(.error, title: failure.title, detail: failure.reason))
        if let running {
            store.noticeCenter.finish(running, with: content)
        } else {
            post(content, in: view)
        }
    }

    /// Posts a notice of the user's own paste in the window of `view`, else where Drakkar's own notices go.
    @discardableResult
    private func post(_ content: NoticeContent, lifetime: NoticeLifetime? = nil, in view: TerminalView) -> UUID {
        if let stack = NoticeStack.of(view.window) {
            return stack.post(content, category: nil, lifetime: lifetime)
        }
        return store.noticeCenter.post(content, category: nil, in: store.appNoticeWindow, lifetime: lifetime)
    }
}
