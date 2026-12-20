/// The `ssh` a script of an automation finds first in its `PATH`: `ssh <connection> <command>` through a program of
/// Drakkar's, which keeps the key, so the script never sees one.
package struct AutomationSSHCommand: Sendable, Hashable {
    /// The variable a run keeps the command's folder in until a script starts: the folder begins the script's `PATH`,
    /// the variable never reaches it.
    package static let pathVariable = "DRAKKAR_SSH_BIN"
    /// The command's file in its folder.
    package static let fileName = "ssh"

    /// The connections a script may reach; their names hold nothing a shell would read.
    package var names: [String]
    /// The path of the program that reaches them.
    package var program: String
    /// The program's subcommand that runs one command on a connection's host, as
    /// `<subcommand> <connection> --exec <command>`.
    package var subcommand: String
    /// The variables the program gets besides the script's, by name.
    package var environment: [String: String]

    package init(names: [String], program: String, subcommand: String, environment: [String: String] = [:]) {
        self.names = names
        self.program = program
        self.subcommand = subcommand
        self.environment = environment
    }

    /// The text of the command, a shell script.
    package var script: String {
        let variables = environment.keys.sorted().map { "\($0)=\(ShellQuote.word(environment[$0] ?? "")) " }
        return """
            #!/bin/sh
            case "$1" in
              \(names.map(ShellQuote.word).joined(separator: "|"))) ;;
              *) echo "ssh: use a connection of this automation: \(names.joined(separator: " "))" >&2; exit 64 ;;
            esac
            name=$1
            shift
            \(variables.joined())exec \(ShellQuote.word(program)) \(subcommand) "$name" --exec "$*"

            """
    }
}
