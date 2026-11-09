import DrakkarProtocol

/// `drakkar-host session <id> [--detach] [--cwd <folder>] [--size <cols>x<rows>] -- <program> [arguments…]`.
///
/// The program gets the session's environment as it is: whoever starts the session builds it.
package struct SessionCommand: Hashable, Sendable {
    package var id: SessionID
    /// Starts the session in the background and returns, as the daemon does.
    package var detach = false
    /// The folder the program starts in, `nil` for the session's.
    package var cwd: String?
    /// The terminal's size when the program starts.
    package var size = SessionCommand.defaultSize
    package var program: [String]

    /// The size of a session nobody gave one: the classic terminal's.
    package static let defaultSize = TerminalSize(cols: 80, rows: 24)

    package init(id: SessionID, cwd: String?, size: TerminalSize, program: [String]) {
        self.id = id
        self.cwd = cwd
        self.size = size
        self.program = program
    }

    /// Reads the arguments after `session`.
    ///
    /// - Returns: The command, `nil` for arguments it does not take.
    package init?(arguments: [String]) {
        guard let first = arguments.first, let id = SessionID(first),
            let separator = arguments.firstIndex(of: "--"), separator < arguments.count - 1
        else { return nil }
        self.id = id
        program = Array(arguments[(separator + 1)...])
        var options = arguments[1..<separator].makeIterator()
        while let option = options.next() {
            switch option {
            case "--detach":
                detach = true
            case "--cwd":
                guard let folder = options.next(), folder.hasPrefix("/") else { return nil }
                cwd = folder
            case "--size":
                guard let text = options.next(), let size = Self.size(text) else { return nil }
                self.size = size
            default:
                return nil
            }
        }
    }

    /// The arguments after `session` that start the same session.
    package var arguments: [String] {
        var arguments = [id.rawValue]
        if detach { arguments.append("--detach") }
        if let cwd { arguments += ["--cwd", cwd] }
        arguments += ["--size", "\(size.cols)x\(size.rows)", "--"]
        return arguments + program
    }

    private static func size(_ text: String) -> TerminalSize? {
        let parts = text.split(separator: "x")
        guard parts.count == 2, let cols = UInt16(parts[0]), let rows = UInt16(parts[1]), cols > 0, rows > 0 else {
            return nil
        }
        return TerminalSize(cols: cols, rows: rows)
    }
}
