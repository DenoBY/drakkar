import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `codex` of Drakkar's shells: runs a conversation typed there as a tab does, so it shows its status in the pane.
///
/// Settings a person types (`-c`, `-m`, `-s`, `-a`) go to the tab's server, which alone takes them for a resumed
/// session. A command that opens no conversation, and one with any other option, runs as it was typed.
struct CodexShim: Sendable, Hashable {
    var shim: CodexAgentSupport.Shim
    var files: CodexLaunchFiles
    var proxyFile: URL

    /// The commands of `codex` that open no conversation of this pane.
    static let subcommands = [
        "agents", "exec", "e", "review", "login", "logout", "mcp", "plugin", "mcp-server", "app-server",
        "remote-control", "app", "completion", "update", "doctor", "sandbox", "debug", "apply", "a", "queue", "archive",
        "delete", "migrate-rollouts", "migrate-nfs-db", "unarchive", "exec-server", "features", "cloud", "help",
    ]

    func script(address: HookAddress) -> String {
        let quote = ShellQuote.word
        let shell = ShellVariables.self
        let lookup =
            shim.program.map { "real=\(quote($0.path(percentEncoded: false)))" }
            ?? ShellShim.programLookup("codex", fallbacks: shim.fallbacks)
        let proxy = quote(proxyFile.path(percentEncoded: false))
        let sockets = quote(files.sockets.folder.path(percentEncoded: false))
        return """
            #!/bin/bash
            # Written by Drakkar on every launch; do not edit. Runs your codex with Drakkar's hooks
            # so a codex typed in a Drakkar shell shows its status in the pane.
            shim=\(quote(shim.file.path(percentEncoded: false)))
            shims=$shim${\(shell.visitedShims):+:$\(shell.visitedShims)}
            old_ifs=$IFS
            \(lookup)
            if [ -z "$real" ] || [ ! -x "$real" ]; then
              echo "codex: command not found" >&2
              exit 127
            fi
            export \(shell.visitedShims)="$shims"
            typed=("$@")
            run_alone() {
              if [ -r \(proxy) ]; then . \(proxy); fi
              exec "$real" "${typed[@]}"
            }
            if [ -z "${\(shell.paneID)-}" ] || [ -n "${\(DrakkarEnvironment.agentID)-}" ] || [ -n "${\(CodexVariables.insideCodex)-}" ]; then
              run_alone
            fi
            [ -t 0 ] && [ -t 1 ] || run_alone
            case ${1-} in
              \(Self.subcommands.joined(separator: " | "))) run_alone ;;
            esac
            server=() window=()
            setting() { server+=(-c "$1=\\"$(printf '%s' "$2" | sed 's/[\\\\"]/\\\\&/g')\\""); }
            while [ $# -gt 0 ]; do
              case $1 in
                --) window+=("$@"); break ;;
                -c | --config) [ $# -gt 1 ] || run_alone; server+=(-c "$2"); shift ;;
                --config=*) server+=(-c "${1#*=}") ;;
                -m | --model) [ $# -gt 1 ] || run_alone; setting model "$2"; shift ;;
                --model=*) setting model "${1#*=}" ;;
                -s | --sandbox) [ $# -gt 1 ] || run_alone; setting sandbox_mode "$2"; shift ;;
                --sandbox=*) setting sandbox_mode "${1#*=}" ;;
                -a | --ask-for-approval) [ $# -gt 1 ] || run_alone; setting approval_policy "$2"; shift ;;
                --ask-for-approval=*) setting approval_policy "${1#*=}" ;;
                --last | --all) window+=("$1") ;;
                -?*) run_alone ;;
                *) window+=("$1") ;;
              esac
              shift
            done
            export \(DrakkarEnvironment.agentID)="$\(shell.paneID)"
            export \(DrakkarEnvironment.token)=\(quote(address.token))
            export \(DrakkarEnvironment.hookURL)=\(quote(address.hookURL))
            \(ShellShim.secretsRequest)
            skills=
            for flow in "${\(CodexVariables.flowPlugins)-}"/*/; do
              # The folder the link leads to now: the link moves on when the flow changes.
              [ -d "$flow\(FlowPlace.Kind.skill.folder)" ] || continue
              skills=$skills${skills:+$nl}$(cd -P "$flow\(FlowPlace.Kind.skill.folder)" && pwd -P)
            done
            socket=\(sockets)$(printf '%s' "$\(shell.paneID)" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9' | cut -c1-16).sock
            set -- \(quote(files.tab.path(percentEncoded: false))) "$real" "$socket" "$skills" "${server[@]}" -- "${window[@]}"
            if [ -n "$secrets" ]; then
              # Set where they can't change the shim's own variables.
              exec /bin/sh -c 'eval "$1"; shift; exec "$@"' sh "$secrets" "$@"
            fi
            exec "$@"

            """
    }
}
