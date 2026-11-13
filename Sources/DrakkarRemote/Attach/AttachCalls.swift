import DrakkarProtocol

// What `drakkar-remote attach` and the app say on the app's attach socket: the frames and JSON-RPC of the host
// protocol, the helper as the client. The helper names its pane; the app knows the machine and the session.

/// The params of `attach.open`, the helper's first call.
package struct AttachOpenParams: Codable, Hashable, Sendable {
    /// The pane the app started the helper for.
    package var pane: String
    /// The pane's token, which the app gave the helper in `DRAKKAR_ATTACH_TOKEN`.
    package var token: String
    /// The size of the surface the helper runs in.
    package var size: TerminalSize
    /// The helper's stream its input goes on, flagged `input`.
    package var inputStream: UInt32

    package init(pane: String, token: String, size: TerminalSize, inputStream: UInt32) {
        self.pane = pane
        self.token = token
        self.size = size
        self.inputStream = inputStream
    }
}

/// The params of `attach.resize`.
package struct AttachResizeParams: Codable, Hashable, Sendable {
    package var size: TerminalSize

    package init(size: TerminalSize) {
        self.size = size
    }
}

extension RPCMethod where Params == AttachOpenParams, Result == TerminalAttachment {
    /// Attaches the helper to its pane's session: the session's output comes on the answer's stream, as
    /// `terminal.attach` gives it, across the app's reconnects to the machine.
    package static var attachOpen: Self { Self("attach.open", changesState: false) }
}

extension RPCMethod where Params == AttachResizeParams, Result == Empty {
    /// Gives the pane's session the surface's new size.
    package static var attachResize: Self { Self("attach.resize", changesState: false) }
}

/// The variable the app gives the helper its pane's token in: not an argument, which every process can read.
package let attachTokenVariable = "DRAKKAR_ATTACH_TOKEN"
