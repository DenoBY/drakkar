import Darwin
import DrakkarProtocol
import DrakkarRemote
import Foundation

/// `drakkar-remote`, the helper a surface of a server's terminal runs.
///
/// `attach --socket <path> --pane <id> --cols <n> --rows <n>`: puts its terminal in raw mode and passes it to the
/// pane's session through the app: the session's bytes to stdout, stdin to the session as soon as it is read,
/// the window's size on SIGWINCH. The pane's token comes in `DRAKKAR_ATTACH_TOKEN`.
@main
enum DrakkarRemoteCommand {
    static let usage = """
        Usage: drakkar-remote attach --socket <path> --pane <id> --cols <n> --rows <n>
          The pane's token comes in DRAKKAR_ATTACH_TOKEN.

        """

    static func main() async {
        guard let options = AttachOptions(Array(CommandLine.arguments.dropFirst())),
            let token = ProcessInfo.processInfo.environment[attachTokenVariable]
        else {
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
        exit(await AttachHelper.run(socket: options.socket, pane: options.pane, token: token, size: options.size))
    }
}

/// The arguments of `attach`.
struct AttachOptions {
    var socket: String
    var pane: String
    var size: TerminalSize

    init?(_ arguments: [String]) {
        guard arguments.first == "attach", arguments.count == 9 else { return nil }
        var values: [String: String] = [:]
        for index in stride(from: 1, to: arguments.count, by: 2) {
            values[arguments[index]] = arguments[index + 1]
        }
        guard let socket = values["--socket"], let pane = values["--pane"],
            let cols = values["--cols"].flatMap(UInt16.init), let rows = values["--rows"].flatMap(UInt16.init),
            cols > 0, rows > 0
        else { return nil }
        self.socket = socket
        self.pane = pane
        size = TerminalSize(cols: cols, rows: rows)
    }
}
