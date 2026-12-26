import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The scripts Codex starts with in Drakkar's panes, which read the token from the environment.
enum CodexScripts {
    /// Sends a hook's input to Drakkar and prints its answer; Codex goes on when Drakkar does not answer.
    static var hook: String {
        """
        #!/bin/sh
        # Written by Drakkar on every launch; do not edit. Tells Drakkar what the Codex of this pane does.
        [ -n "${\(DrakkarEnvironment.hookURL)-}" ] || exit 0
        curl -s -f -m \(CodexServerOptions.hookSeconds - 5) --noproxy '*' -X POST -H 'Content-Type: application/json' \\
          -K /dev/fd/3 --data-binary @- "$\(DrakkarEnvironment.hookURL)" 2>/dev/null 3<<DRAKKAR_HEADERS
        header = "\(HookHeader.token): $\(DrakkarEnvironment.token)"
        header = "\(HookHeader.agent): $\(DrakkarEnvironment.agentID)"
        header = "\(HookHeader.agentKind): \(AgentKind.codex.rawValue)"
        DRAKKAR_HEADERS
        exit 0

        """
    }

    /// Runs one Codex tab: `tab <codex> <socket> <skill folders, one per line> [server options…] -- [window's words…]`.
    ///
    /// The server lives as long as the tab, whichever way it ends: a process of its own watches both, as the window
    /// outlives a closed terminal and a server that died.
    ///
    /// Codex runs only hooks whose hash it was given, and tells the hash itself: it is asked once per version and set of
    /// hooks. A session's own permissions can't come with it, so the window gets none.
    static func tab(folder: URL, options: CodexServerOptions) -> String {
        let quoted = { (words: [String]) in words.map(ShellQuote.word).joined(separator: " ") }
        return """
            #!/bin/bash
            # Written by Drakkar on every launch; do not edit. Runs the Codex of one Drakkar tab: its server, with
            # Drakkar's hooks and tools, and its window. Your ~/.codex/config.toml stays as it is.
            program=$1 socket=$2 skills=$3
            shift 3
            own=()
            while [ $# -gt 0 ] && [ "$1" != -- ]; do own+=("$1"); shift; done
            shift
            here=\(ShellQuote.word(folder.path(percentEncoded: false)))
            hooks=(\(quoted(options.hooks)))
            others=(\(quoted(options.others)))
            users_writable=\(ShellQuote.quoted(options.user.writableRoots.map(CodexConfig.text).joined(separator: ",")))
            if [ -r "${here}\(CodexAgentSupport.proxyFileName)" ]; then . "${here}\(CodexAgentSupport.proxyFileName)"; fi
            \(ShellShim.loopbackExceptions)

            # The folder is the user's alone: whoever reaches a socket drives its agent.
            sockets=${socket%/*}
            (umask 077 && mkdir -p "$sockets") && [ -O "$sockets" ] && chmod 700 "$sockets" || exit 1

            is_ours() { [ -n "$1" ] && ps -ww -o command= -p "$1" 2>/dev/null | grep -qF "unix://$socket"; }
            stop_ours() {
              is_ours "$1" || return 0
              kill "$1" 2>/dev/null
              for _ in $(seq 40); do is_ours "$1" || return 0; sleep 0.05; done
              kill -9 "$1" 2>/dev/null
            }
            # A tab killed outright may have left its server a moment.
            stop_ours "$(cat "$socket.pid" 2>/dev/null)"
            rm -f "$socket" "$socket".*

            \(trust)

            \(gitFolders)

            "$program" "${hooks[@]}" -c "hooks.state={$trusted}" "${others[@]}" "${git_folders[@]}" "${own[@]}" \\
              app-server --listen "unix://$socket" </dev/null >/dev/null 2>"$socket.log" &
            server=$!
            echo "$server" >"$socket.pid"
            printf '%s' "$program" >"$socket.program"
            if [ -n "$skills" ]; then printf '%s\\n' "$skills" >"$socket.skills"; fi
            tab=$$
            (
              trap '' HUP INT
              while kill -0 "$tab" && kill -0 "$server"; do sleep 0.3; done 2>/dev/null
              stop_ours "$(cat "$socket.window" 2>/dev/null)"
              if ! kill -0 "$tab" 2>/dev/null; then
                stop_ours "$server"
                rm -f "$socket" "$socket".*
              fi
            ) </dev/null >/dev/null 2>&1 &

            for _ in $(seq 400); do
              [ -S "$socket" ] || ! kill -0 "$server" 2>/dev/null && break
              sleep 0.025
            done
            status=1
            if [ -S "$socket" ]; then
              case ${1-} in
                resume | fork) window=("$1" --remote "unix://$socket" "${@:2}") ;;
                *) window=(--remote "unix://$socket" "$@") ;;
              esac
              # Else bash itself tells that the window was stopped, over its last screen.
              exec 5>&2 2>/dev/null
              /bin/sh -c 'echo $$ >"$0"; exec "$@"' "$socket.window" "$program" "${window[@]}" 2>&5 5>&-
              status=$?
              exec 2>&5 5>&-
            fi
            if ! kill -0 "$server" 2>/dev/null; then
              # The window was stopped with its screen as it was: the main screen, the cursor and plain input again.
              printf '\\033[?47l\\033[?25h\\033[?2004l\\033[<u\\r\\n'
              stty sane 2>/dev/null
              printf '%s\\n' "The Codex server of this tab stopped."
              tail -n 5 "$socket.log" 2>/dev/null
              status=1
            fi
            kill "$server" 2>/dev/null
            wait "$server" 2>/dev/null
            rm -f "$socket" "$socket".*
            exit "$status"

            """
    }

    /// Sets `trusted` to the hashes of Drakkar's hooks as this Codex tells them.
    private static var trust: String {
        let hello =
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"drakkar","version":"0"},"#
            + #""capabilities":{"experimentalApi":true}}}"#
        let ask = #"{"id":2,"method":"hooks/list","params":{"cwds":["/"]}}"#
        return """
            ask_trust() {
              asking=$(mktemp -d "$sockets/ask.XXXXXX") && mkfifo "$asking/in" || return 1
              "$program" "${hooks[@]}" app-server <"$asking/in" >"$asking/out" 2>/dev/null &
              asked=$!
              # Open both ways, so a Codex that ended at once neither blocks nor kills this script.
              exec 4<>"$asking/in"
              printf '%s\\n' '\(hello)' '{"method":"initialized"}' '\(ask)' >&4
              for _ in $(seq 200); do
                grep -q '"id":2[,}]' "$asking/out" || ! kill -0 "$asked" 2>/dev/null && break
                sleep 0.05
              done
              exec 4>&-
              kill "$asked" 2>/dev/null
              wait "$asked" 2>/dev/null
              grep '"id":2[,}]' "$asking/out" | grep -oE '"(key|currentHash)":"[^"]*"' | awk -F'"' '
                $2 == "key" { key = index($4, "/<session-flags>/") == 1 ? $4 : "" }
                $2 == "currentHash" && key != "" {
                  printf "%s\\"%s\\"={trusted_hash=\\"%s\\"}", (count++ ? "," : ""), key, $4
                }
                END { exit count != \(CodexServerOptions.events.count) }'
              found=$?
              rm -rf "$asking"
              return $found
            }
            asked_of="$("$program" --version </dev/null 2>/dev/null) $(printf '%s ' "${hooks[@]}" | cksum)"
            trusted=
            if [ -r "${here}trust" ]; then { IFS= read -r known; IFS= read -r trusted; } <"${here}trust"; fi
            if [ "$known" != "$asked_of" ] || [ -z "$trusted" ]; then
              if trusted=$(ask_trust); then
                (umask 077 && printf '%s\\n' "$asked_of" "$trusted" >"${here}trust.$$" && mv -f "${here}trust.$$" "${here}trust")
              fi
            fi
            """
    }

    /// Sets `git_folders` to the option that lets the agent of a workspace commit.
    ///
    /// A workspace is a linked worktree: its index and `HEAD` and the repository's objects and branches lie in the main
    /// checkout, which the sandbox closes. The repository's `hooks` and `config` stay closed.
    private static var gitFolders: String {
        """
        writable=
        toml() { printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\\\"]/\\\\&/g')"; }
        open_git_of() {
          [ -f "$1/.git" ] && IFS= read -r git <"$1/.git" || return 0
          git=$(cd "$1" && cd "${git#gitdir: }" 2>/dev/null && pwd -P) || return 0
          case $git in */worktrees/*) ;; *) return 0 ;; esac
          main=${git%/worktrees/*}
          for folder in "$git" "$main/objects" "$main/refs" "$main/logs"; do writable="$writable,$(toml "$folder")"; done
        }
        if [ -n "${\(WorkspaceEnvironment.workspace)-}" ]; then
          open_git_of .
          if [ -n "${\(WorkspaceEnvironment.group)-}" ]; then for project in */; do open_git_of "${project%/}"; done; fi
        fi
        git_folders=()
        if [ -n "$writable" ]; then
          git_folders=(-c "sandbox_workspace_write.writable_roots=[$users_writable${writable:$((${#users_writable} == 0))}]")
        fi
        """
    }
}
