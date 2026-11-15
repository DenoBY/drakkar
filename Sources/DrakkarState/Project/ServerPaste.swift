import DrakkarProtocol
import Foundation

/// A file pasted or dropped on the pane of a server's session: it goes up to the session's folder on the server, whose
/// program can read neither this Mac's clipboard nor its paths, and the pane pastes its path there.
package nonisolated struct ServerPasteFile: Sendable, Hashable {
    /// Its name, which the server keeps as one word.
    package var name: String
    package var bytes: [UInt8]

    package init(name: String, bytes: [UInt8]) {
        self.name = name
        self.bytes = bytes
    }
}

/// Why a paste on the pane of a server's session did not happen, as its notice tells.
package nonisolated struct ServerPasteFailure: Error, Sendable, Hashable {
    /// `Couldn’t paste the image`.
    package var title: String
    /// Why, a sentence: `Not connected to the server`.
    package var reason: String

    package init(title: String, reason: String) {
        self.title = title
        self.reason = reason
    }
}

/// The rules and words of a paste on the pane of a server's session.
package nonisolated enum ServerPaste {
    /// The largest file a paste takes, as the server's host does.
    package static let limit = TerminalPaste.limit
    /// How long a paste goes up before its notice tells it is under way: a quick one tells nothing.
    package static let quietTime = Duration.milliseconds(500)

    /// The name a pasted image goes up with: `paste-20261115-142530.png`.
    package static func imageName(at date: Date, in timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let time = String(format: "%02d%02d%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        return "paste-\(day)-\(time).png"
    }

    /// Names what a paste carries, as its notices do.
    ///
    /// - Parameter files: The names of the files pasted; `nil` for the clipboard's image.
    /// - Returns: `the image`, `notes.txt`, `3 files`.
    package static func subject(files: [String]?) -> String {
        guard let files else { return "the image" }
        return files.count == 1 ? files[0] : "\(files.count) files"
    }

    /// The title of the notice of a paste under way: `Uploading the image…`.
    package static func uploadingTitle(_ subject: String) -> String {
        "Uploading \(subject)…"
    }

    /// The title of the notice of a paste that failed: `Couldn’t paste the image`.
    package static func failureTitle(_ subject: String) -> String {
        "Couldn’t paste \(subject)"
    }

    /// Tells why a file of this Mac does not go up.
    ///
    /// - Parameters:
    ///   - name: The file's name.
    ///   - size: Its size in bytes.
    ///   - isFolder: Whether it is a folder, which a paste does not take.
    /// - Returns: The reason, a sentence; `nil` when the file goes up.
    package static func refusal(of name: String, size: Int, isFolder: Bool) -> String? {
        if isFolder { return "\(name) is a folder; only files can be pasted." }
        if size > limit { return "\(name) is larger than \(limitText)." }
        return nil
    }

    /// The limit as the notices say it: `64 MB`.
    package static var limitText: String { "\(limit >> 20) MB" }

    /// Why the server did not take `name`, as its host answered.
    static func reason(_ error: HostError, name: String) -> String {
        switch error {
        case .offline: "Not connected to the server."
        case .refused(.tooLarge): "\(name) is larger than \(limitText)."
        case .refused(.notOnThisMachine): "This machine doesn’t take pasted files."
        case .notFound: "The terminal’s session has ended."
        case .outcomeUnknown: "The connection dropped while \(name) was uploading."
        default: HostErrorText.sentence(error)
        }
    }
}

extension ServerSession {
    /// Uploads `file` into the session's folder on its server.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - subject: What the notice of a failure names.
    /// - Returns: The file's path on the server.
    /// - Throws: ``ServerPasteFailure`` with why the server did not take it.
    package nonisolated func upload(_ file: ServerPasteFile, subject: String) async throws(ServerPasteFailure) -> String
    {
        let id = id
        do {
            let pasted = try await client.call(uploading: file.bytes) { stream in
                (.terminalPasteUpload, TerminalPasteParams(sessionId: id, name: file.name, upload: stream))
            }
            return pasted.path
        } catch {
            throw ServerPasteFailure(
                title: ServerPaste.failureTitle(subject),
                reason: ServerPaste.reason(error, name: file.name)
            )
        }
    }
}
