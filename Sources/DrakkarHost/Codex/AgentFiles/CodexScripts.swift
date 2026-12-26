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

    /// Runs one Codex tab: `tab <codex> <socket> <flow> <skills> [server options…] -- [window's words…]`, the two folders
    /// empty for none.
    ///
    /// The server lives as long as the tab, whichever way it ends: a process of its own watches both, as the window
    /// outlives a closed terminal and a server that died.
    ///
    /// Codex runs only hooks whose hash it was given, and tells the hash itself (``trust``). A session's own permissions
    /// can't come with it, so the window gets none.
    static func tab(folder: URL, options: CodexServerOptions) -> String {
        let quoted = { (words: [String]) in words.map(ShellQuote.word).joined(separator: " ") }
        return """
            #!/bin/bash
            # Written by Drakkar on every launch; do not edit. Runs the Codex of one Drakkar tab: its server, with
            # Drakkar's hooks and tools, and its window. Your ~/.codex/config.toml stays as it is.
            program=$1 socket=$2 flow=$3 skills=$4
            shift 4
            own=()
            while [ $# -gt 0 ] && [ "$1" != -- ]; do own+=("$1"); shift; done
            shift
            here=\(ShellQuote.word(folder.path(percentEncoded: false)))
            own_hooks=\(ShellQuote.word(options.hookRows.joined(separator: "\n")))
            others=(\(quoted(options.others)))
            if [ -r "${here}\(CodexAgentSupport.proxyFileName)" ]; then . "${here}\(CodexAgentSupport.proxyFileName)"; fi
            \(ShellShim.loopbackExceptions)

            # The folder is the user's alone: whoever reaches a socket drives its agent.
            sockets=${socket%/*}
            (umask 077 && mkdir -p "$sockets" "${here}tabs") && [ -O "$sockets" ] && chmod 700 "$sockets" || exit 1
            # Beside the socket, in a temporary folder, the agent itself could change what Drakkar reads and runs.
            name=${socket##*/}
            record=${here}tabs/${name%.sock}
            drop_records() { rm -f "$socket" "$record".*; }

            is_ours() { [ -n "$1" ] && ps -ww -o command= -p "$1" 2>/dev/null | grep -qF "unix://$socket"; }
            stop_ours() {
              is_ours "$1" || return 0
              kill "$1" 2>/dev/null
              for _ in $(seq 40); do is_ours "$1" || return 0; sleep 0.05; done
              kill -9 "$1" 2>/dev/null
            }
            # A tab killed outright may have left its processes a moment.
            stop_ours "$(cat "$record.window" 2>/dev/null)"
            stop_ours "$(cat "$record.pid" 2>/dev/null)"
            drop_records

            [ -d "$flow" ] || flow=
            if [ -n "$flow" ]; then export \(CodexVariables.flow)="$flow"; else unset \(CodexVariables.flow); fi
            find "$here" -maxdepth 1 -name 'ask.*' -mmin +5 -exec rm -rf {} + 2>/dev/null
            place=${PWD##*/}-$(printf '%s' "$PWD" | cksum | cut -d ' ' -f 1)
            export \(CodexVariables.plans)="${here}plans/$place"
            (umask 077 && mkdir -p "$\(CodexVariables.plans)")
            # Codex takes no path with links in it.
            plans_folder=$(cd -P "$\(CodexVariables.plans)" && pwd -P)

            \(trust)

            "$program" "${hooks[@]}" -c "hooks.state={$trusted}" "${others[@]}" "${roles[@]}" "${added[@]}" "${own[@]}" \\
              app-server --listen "unix://$socket" </dev/null >/dev/null 2>"$record.log" &
            server=$!
            echo "$server" >"$record.pid"
            printf '%s' "$program" >"$record.program"
            printf '%s' "$count" >"$record.hooks"
            if [ -d "$skills" ]; then printf '%s\\n' "$skills" >"$record.skills"; fi
            if [ ${#own[@]} -gt 0 ]; then printf '%s\\n' "${own[@]}" >"$record.options"; fi
            # Once this tab is gone, the next one of the pane may already have its own records there.
            is_current() { [ "$(cat "$record.pid" 2>/dev/null)" = "$server" ]; }
            tab=$$
            (
              trap '' HUP INT
              while kill -0 "$tab" && kill -0 "$server"; do sleep 0.3; done 2>/dev/null
              if is_current; then stop_ours "$(cat "$record.window" 2>/dev/null)"; fi
              if ! kill -0 "$tab" 2>/dev/null; then
                stop_ours "$server"
                if is_current; then drop_records; fi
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
              /bin/sh -c 'echo $$ >"$0"; exec "$@"' "$record.window" "$program" "${window[@]}" 2>&5 5>&-
              status=$?
              exec 2>&5 5>&-
            fi
            if ! kill -0 "$server" 2>/dev/null; then
              # The window was stopped with its screen as it was: the main screen, the cursor and plain input again.
              printf '\\033[?47l\\033[?25h\\033[?2004l\\033[<u\\r\\n'
              stty sane 2>/dev/null
              printf '%s\\n' "The Codex server of this tab stopped."
              tail -n 5 "$record.log" 2>/dev/null
              status=1
            fi
            kill "$server" 2>/dev/null
            wait "$server" 2>/dev/null
            if is_current; then drop_records; fi
            exit "$status"

            """
    }

    /// Sets `hooks`, `roles` and `added` to options of the server, `trusted` to the hashes of the hooks as this Codex tells
    /// them and `count` to their number; what Codex does not take of the flow goes to the record `refused`.
    ///
    /// An event, a key or a kind of hook Codex does not know keeps its server from starting, and only Codex knows which: a
    /// flow it refuses is left without its hooks, and each is asked about by itself, so its page says which.
    private static var trust: String {
        let request = { (id: Int, method: String, parameters: String) in
            #"{"id":\#(id),"method":"\#(method)","params":\#(parameters)}"#
        }
        let hello = request(
            1,
            "initialize",
            #"{"clientInfo":{"name":"drakkar","version":"0"},"capabilities":{"experimentalApi":true}}"#
        )
        let subagents = FlowPlace.folder(of: .subagent, for: .codex)
        return #"""
            tab_key=$(printf '\t')
            # A string of JSON and of TOML.
            quote() { printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')"; }
            # Codex takes one list per event: the hooks of the rows $1 go after Drakkar's.
            take_hooks() {
              hooks=()
              while IFS= read -r option; do hooks+=(-c "$option"); done < <(
                printf '%s\n' "$own_hooks" "$1" | awk -F '\t' '
                  NF < 2 { next }
                  $2 ~ /^=/ { alone[$1] = substr($2, 2) }
                  $1 in groups { groups[$1] = groups[$1] (groups[$1] != "" && $2 != "" ? "," : "") $2; next }
                  { events[++n] = $1; groups[$1] = $2 }
                  END {
                    for (i = 1; i <= n; i++) {
                      event = events[i]
                      printf "hooks.%s=%s\n", event, (event in alone) ? alone[event] : "[" groups[event] "]"
                    }
                  }'
              )
            }
            # Asks a server with `hooks` and the options given; `told` is what it answers, `said` its last words.
            ask() {
              told= said=
              asking=$(mktemp -d "${here}ask.XXXXXX") && mkfifo "$asking/in" || return 1
              # The user's config holds keys of their servers: only the list asked for is kept.
              "$program" "${hooks[@]}" "$@" app-server <"$asking/in" 2>"$asking/err" > >(awk '
                /"id":3[,}]/ {
                  has = match($0, /"writable_roots":\[("([^"\\]|\\.)*",?)*\]/)
                  $0 = "{\"id\":3,\"result\":{" (has ? substr($0, RSTART, RLENGTH) : "") "}}"
                }
                { print; fflush() }' >"$asking/out") &
              asked=$!
              # Open both ways, so a Codex that ended at once neither blocks nor kills this script.
              exec 4<>"$asking/in"
              printf '%s\n' '\#(hello)' '{"method":"initialized"}' \
                '\#(request(2, "hooks/list", #"{"cwds":["/"]}"#))' \
                "{\"id\":3,\"method\":\"config/read\",\"params\":{\"cwd\":$(quote "$PWD")}}" \
                '\#(request(4, "experimentalFeature/list", "{}"))' >&4
              for _ in $(seq 400); do
                [ "$(grep -cE '"id":[234][,}]' "$asking/out")" -ge 3 ] || ! kill -0 "$asked" 2>/dev/null && break
                sleep 0.025
              done
              exec 4>&-
              kill "$asked" 2>/dev/null
              for _ in $(seq 40); do kill -0 "$asked" 2>/dev/null || break; sleep 0.025; done
              kill -9 "$asked" 2>/dev/null
              wait "$asked" 2>/dev/null
              told=$(cat "$asking/out") said=$(cat "$asking/err")
              rm -rf "$asking"
            }
            answer() { printf '%s\n' "$told" | grep -E "\"id\":$1[,}]" | grep '"result":'; }
            # Whether the server took Drakkar's hooks and all of the rows $1.
            takes() {
              wanted=$(printf '%s\n' "$1" | awk -F '\t' -v own=\#(CodexServerOptions.events.count) '{ own += $4 } END { print own }')
              count=$(answer 2 | grep -oE '"key":"/<session-flags>/' | grep -c .)
              [ "$count" -ge "$wanted" ]
            }
            refuse() { printf '\036%s\n%s\n' "$1" "$2" >>"$record.refused"; }
            why() { if [ -n "$(answer 2)" ]; then answer 2; else printf '%s\n' "$said"; fi; }

            rows= roles=() added=() trusted=
            if [ -n "$flow" ]; then
              rows=$(cat "$flow/\#(CodexFlowHook.listName)" 2>/dev/null)
              for role in "$flow"/\#(FlowPlace.Kind.subagent.folder)/*.toml; do
                [ -f "$role" ] || continue
                role_name=${role##*/}
                roles+=(-c "agents.${role_name%.toml}={config_file=$(quote "$role")}")
              done
            fi
            # Leaves out what Codex does not start with: each subagent, and all hooks for one of them.
            find_refused() {
              whole=$(why) began=$SECONDS
              every_role=("${roles[@]}") roles=()
              take_hooks ''
              ask
              takes '' || return
              for role in "${every_role[@]}"; do
                [ "$role" != -c ] && [ $((SECONDS - began)) -lt \#(searchSeconds) ] || continue
                ask -c "$role"
                role_name=${role#agents.}
                if takes ''; then roles+=(-c "$role"); else refuse "\#(subagents)/${role_name%%=*}.toml" "$(why)"; fi
              done
              is_whole=1
              while IFS= read -r line <&3; do
                [ $((SECONDS - began)) -lt \#(searchSeconds) ] || break
                these=$(printf '%s\n' "$rows" | grep -F "$tab_key$line$tab_key")
                take_hooks "$these"
                ask
                takes "$these" || { is_whole= && refuse "$line" "$(why)"; }
              done 3< <(printf '%s\n' "$rows" | cut -f 3 | sort -u)
              take_hooks "$rows"
              if [ -n "$is_whole" ]; then
                ask "${roles[@]}"
                if takes "$rows"; then return; fi
                refuse '' "$whole"
              fi
              take_hooks ''
              ask "${roles[@]}"
              takes ''
            }
            take_hooks "$rows"
            ask "${roles[@]}"
            takes "$rows" || find_refused
            trusted=$(answer 2 | grep -oE '"(key|currentHash)":"[^"]*"' | awk -F'"' '
              $2 == "key" { key = index($4, "/<session-flags>/") == 1 ? $4 : "" }
              $2 == "currentHash" && key != "" {
                printf "%s\"%s\"={trusted_hash=\"%s\"}", (n++ ? "," : ""), key, $4
              }')
            for role in "${roles[@]}"; do
              [ "$role" != -c ] || continue
              role_name=${role#agents.}
              role_name=${role_name%%=*}
              skipped=$(printf '%s\n' "$told" | grep '"method":"configWarning"' | grep -F "/$role_name.toml" | head -n 1)
              [ -z "$skipped" ] || refuse "\#(subagents)/$role_name.toml" "$skipped"
            done
            # A list of the user's own is replaced, not added to.
            case "${own[*]}" in
              *writable_roots*) ;;
              *)
                if [ -n "$plans_folder" ] && [ ! -L "$\#(CodexVariables.plans)" ] && [ -n "$(answer 3)" ]; then
                  roots=$(answer 3 | grep -oE '"writable_roots":\[("([^"\\]|\\.)*",?)*\]' | head -n 1)
                  roots=${roots#*:[}
                  roots=${roots%]}
                  added+=(-c "sandbox_workspace_write.writable_roots=[$roots${roots:+,}$(quote "$plans_folder")]")
                fi
                ;;
            esac
            if answer 4 | grep -q '"name":"\#(questionWindow)"'; then
              # Else Codex warns of it in every tab.
              added+=(-c features.\#(questionWindow)=true -c suppress_unstable_features_warning=true)
            fi
            # An option Codex does not know would keep it from starting.
            if [ ${#added[@]} -gt 0 ]; then
              ask "${added[@]}"
              [ -n "$(answer 2)" ] || added=()
            fi
            """#
    }

    private static let searchSeconds = 15

    /// Lets Codex ask in its own window outside of its plan mode, in the version that has it.
    private static let questionWindow = "default_mode_request_user_input"
}
