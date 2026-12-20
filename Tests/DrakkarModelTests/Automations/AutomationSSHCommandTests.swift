import DrakkarModel
import Testing

@Suite("The ssh a script of an automation calls its connections by")
struct AutomationSSHCommandTests {
    @Test("A server's ssh runs drakkar-host's subcommand for the connections named, and refuses any other")
    func server() {
        let command = AutomationSSHCommand(
            names: ["prod", "ops.web"],
            program: "/home/dev/.drakkar-host/bin/drakkar-host",
            subcommand: "mcp-ssh"
        )
        #expect(
            command.script == """
                #!/bin/sh
                case "$1" in
                  prod|ops.web) ;;
                  *) echo "ssh: use a connection of this automation: prod ops.web" >&2; exit 64 ;;
                esac
                name=$1
                shift
                exec /home/dev/.drakkar-host/bin/drakkar-host mcp-ssh "$name" --exec "$*"

                """
        )
    }

    @Test("The Mac's ssh tells Drakkar's binary its data folder, each path quoted for the shell")
    func mac() {
        let command = AutomationSSHCommand(
            names: ["prod"],
            program: "/Applications/My Drakkar.app/Contents/MacOS/Drakkar",
            subcommand: "mcp:ssh",
            environment: ["DRAKKAR_SUPPORT_DIR": "/Users/dev/Library/Application Support/Drakkar"]
        )
        let exec =
            "DRAKKAR_SUPPORT_DIR='/Users/dev/Library/Application Support/Drakkar' "
            + "exec '/Applications/My Drakkar.app/Contents/MacOS/Drakkar' mcp:ssh \"$name\" --exec \"$*\""
        #expect(command.script.split(separator: "\n").last.map(String.init) == exec)
    }
}
