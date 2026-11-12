import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation
import os

/// The terminals of servers' sessions in panes: each pane's surface runs `drakkar-remote attach`, which the broker
/// attaches to the session over the server's one connection.
///
/// The broker comes once the servers' private folder is ready (``use(_:)``); a pane opened before has no terminal.
package actor AttachedTerminals: ServerTerminals {
    /// The helper in the app's bundle.
    private let helper: String
    /// The folder a surface starts in on this Mac: the session's own folder is on the server.
    private let directory: URL
    private var broker: AttachBroker?
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    /// - Parameters:
    ///   - helper: The helper in the app's bundle.
    ///   - directory: The folder a surface starts in on this Mac.
    package init(helper: String, directory: URL) {
        self.helper = helper
        self.directory = directory
    }

    /// The helper next to the app's own executable.
    package static var bundledHelper: String {
        Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "drakkar-remote")
            .path(percentEncoded: false) ?? "drakkar-remote"
    }

    /// Starts `broker` and attaches the panes through it from now on.
    package func use(_ broker: AttachBroker) async {
        do {
            try await broker.start()
            self.broker = broker
        } catch {
            Self.log.error("No terminals on servers this run: \(String(describing: error), privacy: .private)")
        }
    }

    /// Stops the broker, before the app quits; the helpers attached end with their surfaces.
    package func stop() async {
        await broker?.stop()
        broker = nil
    }

    package func attach(pane: UUID, to session: TerminalSessionID, on client: HostClient, size: TerminalSize) async
        -> PaneCommand?
    {
        guard let broker else { return nil }
        let name = pane.uuidString.lowercased()
        let token = await broker.register(name, AttachBroker.Pane(client: client, session: session))
        let arguments = [
            helper, "attach", "--socket", broker.socketPath, "--pane", name,
            "--cols", String(size.cols), "--rows", String(size.rows),
        ]
        return PaneCommand(
            command: arguments.map(Self.quoted).joined(separator: " "),
            directory: directory,
            environment: [attachTokenVariable: token]
        )
    }

    package func waitAttached(pane: UUID, within limit: Duration) async -> Bool {
        guard let broker else { return false }
        return await broker.waitAttached(pane.uuidString.lowercased(), within: limit)
    }

    package func endedWithMachine(pane: UUID) async -> Date? {
        await broker?.endedWithMachine(pane.uuidString.lowercased())
    }

    package func release(pane: UUID) async {
        await broker?.remove(pane.uuidString.lowercased())
    }

    /// `value` in single quotes for the surface's shell.
    private static func quoted(_ value: String) -> String {
        "'" + value.replacing("'", with: "'\\''") + "'"
    }
}
