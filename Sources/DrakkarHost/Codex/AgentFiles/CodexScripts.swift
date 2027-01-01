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

    /// Runs one Codex tab: `tab <codex> <socket> <flow> <project> [server options…] -- [window's words…]`: the folder of the
    /// flow and the one whose `.claude/skills` the tab gets, empty for none.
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
            program=$1 socket=$2 flow=$3 project=$4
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

            # The `ps` of small Linux systems takes no `-p`, and some have none.
            words_of() {
              if [ -d /proc/self ]; then tr '\\0' ' ' <"/proc/$1/cmdline"; else ps -ww -o command= -p "$1"; fi 2>/dev/null
            }
            is_ours() { [ -n "$1" ] && words_of "$1" | grep -qF "unix://$socket"; }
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
            asks_trust=${\(CodexVariables.asksTrust)-}
            unset \(CodexVariables.asksTrust)
            if [ -n "$flow" ]; then export \(CodexVariables.flow)="$flow"; else unset \(CodexVariables.flow); fi
            find "$here" -maxdepth 1 -name 'ask.*' -mmin +5 -exec rm -rf {} + 2>/dev/null
            place=${PWD##*/}-$(printf '%s' "$PWD" | cksum | cut -d ' ' -f 1)
            export \(CodexVariables.plans)="${here}plans/$place"
            (umask 077 && mkdir -p "$\(CodexVariables.plans)")
            # Codex takes no path with links in it.
            plans_folder=$(cd -P "$\(CodexVariables.plans)" && pwd -P)

            \(trust)
            if [ -n "$remark" ]; then
              printf '%s\\n' "$remark"
              # The window takes the whole screen: until a key, or long enough to read.
              read -rsn 1 -t 5
            fi

            "$program" "${hooks[@]}" -c "hooks.state={$trusted}" "${others[@]}" "${roles[@]}" "${added[@]}" \\
              "${inherited[@]}" "${own[@]}" \\
              app-server --listen "unix://$socket" </dev/null >/dev/null 2>"$record.log" &
            server=$!
            echo "$server" >"$record.pid"
            printf '%s' "$program" >"$record.program"
            printf '%s' "$count" >"$record.hooks"
            skills=$flow/\(FlowPlace.Kind.skill.folder)
            if [ -n "$flow" ] && [ -d "$skills" ]; then printf '%s\\n' "$skills" >"$record.skills"; fi
            if [ -n "$project" ]; then printf '%s\\n%s\\n' "$project" "$level" >"$record.project"; fi
            if [ ${#own[@]} -gt 0 ]; then printf '%s\\n' "${own[@]}" >"$record.options"; fi
            # Once this tab is gone, the next one of the pane may already have its own records there.
            is_current() { [ "$(cat "$record.pid" 2>/dev/null)" = "$server" ]; }
            tab=$$
            (
              trap '' HUP INT
              while kill -0 "$tab" && kill -0 "$server"; do
                if [ -e "$record.reopen" ] && is_current && mv "$record.reopen" "$record.reopening"; then
                  stop_ours "$(cat "$record.window")"
                fi
                sleep 0.3
              done 2>/dev/null
              # More than once: the tab may have been opening its window again.
              while is_current; do
                stop_ours "$(cat "$record.window" 2>/dev/null)"
                kill -0 "$tab" 2>/dev/null || break
                sleep 0.3
              done
              if ! kill -0 "$tab" 2>/dev/null; then
                stop_ours "$server"
                if is_current; then stop_ours "$(cat "$record.window" 2>/dev/null)"; drop_records; fi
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
              \(runWindow)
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

    /// Runs the window, and another after each one Drakkar has the tab close.
    private static let runWindow = #"""
        # Else bash itself tells that the window was stopped, over its last screen.
        exec 5>&2 2>/dev/null
        terminal_before=$(stty -g)
        while :; do
          /bin/sh -c 'echo $$ >"$0"; exec "$@"' "$record.window" "$program" "${window[@]}" 2>&5 5>&-
          status=$?
          # A window the user left meanwhile ended by itself, and stays closed.
          [ "$status" -gt 128 ] && [ -s "$record.reopening" ] && kill -0 "$server" || break
          window=(resume --remote "unix://$socket" "$(cat "$record.reopening")")
          rm -f "$record.reopening"
          # The last frame stays until the new window draws its own; raw, the terminal keeps for it what is typed
          # meanwhile, and ⌃C does not end the tab. Codex says its last words with the output as it found it.
          printf '\033[?2026h\033[<u\033[?47l\033[?25h\033[?2004l\033[<u'
          stty raw -echo opost onlcr
          is_reopened=1
        done
        if [ -n "${is_reopened-}" ]; then stty "$terminal_before"; fi
        exec 2>&5 5>&-
        """#

    /// Sets `hooks`, `roles` and `added` to options of the server, `trusted` to the hashes of the hooks as this Codex tells
    /// them and `count` to their number; what Codex does not take of the flow goes to the record `refused`.
    ///
    /// An event, a key or a kind of hook Codex does not know keeps its server from starting, and only Codex knows which:
    /// each hook of a flow it refuses is asked about by itself, and the tab goes without the refused ones.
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
            # The user's config holds keys of their servers: only the list and the answer about the folder are kept.
            without_keys() {
              TRUST_KEYS=$trust_keys awk '
              /"id":3[,}]/ && !/"result":/ { $0 = "{\"id\":3,\"error\":{}}" }
              /"id":3[,}]/ && /"result":/ {
                kept = match($0, /"writable_roots":\[("([^"\\]|\\.)*",?)*\]/) ? substr($0, RSTART, RLENGTH) "," : ""
                level = ""
                n = split(ENVIRON["TRUST_KEYS"], keys, "\n")
                for (i = 1; i <= n && level == ""; i++) {
                  if (keys[i] == "" || !(at = index($0, keys[i]))) continue
                  rest = substr($0, at + length(keys[i]))
                  level = rest ~ /^trusted"/ ? "trusted" : rest ~ /^untrusted"/ ? "untrusted" : ""
                }
                # Told among the origins of settings, which leave out the defaults.
                own_limit = /"project_doc_max_bytes":\{/ ? "true" : "false"
                $0 = "{\"id\":3,\"result\":{" kept "\"ownDocumentLimit\":" own_limit ",\"trust\":\"" level "\"}}"
              }
              { print; fflush() }'
            }
            # The awk of Debian and Ubuntu, mawk, holds what it reads until its buffer is full, and Ubuntu's a line longer
            # than the buffer until the end even with `-W interactive`: there each answer has an awk of its own.
            kept_answers() {
              case $(awk -W version 2>&1 </dev/null) in
                mawk*) while IFS= read -r reply; do printf '%s\n' "$reply" | without_keys; done ;;
                *) without_keys ;;
              esac
            }
            # Asks a server with the options given the requests of `requests`, $1 of them; `told` is what it answers, `said`
            # its last words.
            converse() {
              replies=$1 told= said=
              shift
              asking=$(mktemp -d "${here}ask.XXXXXX") && mkfifo "$asking/in" || return 1
              "$program" "$@" app-server <"$asking/in" 2>"$asking/err" > >(kept_answers >"$asking/out") &
              asked=$!
              # Open both ways, so a Codex that ended at once neither blocks nor kills this script.
              exec 4<>"$asking/in"
              printf '%s\n' '\#(hello)' '{"method":"initialized"}' "${requests[@]}" >&4
              for _ in $(seq 400); do
                [ "$(grep -cE '"id":[2345][,}]' "$asking/out")" -ge "$replies" ] || ! kill -0 "$asked" 2>/dev/null && break
                sleep 0.025
              done
              exec 4>&-
              # Else bash itself tells the tab that a server slow to stop was stopped.
              {
                kill "$asked"
                for _ in $(seq 40); do kill -0 "$asked" || break; sleep 0.025; done
                kill -9 "$asked"
                wait "$asked"
              } 2>/dev/null
              told=$(cat "$asking/out") said=$(cat "$asking/err")
              rm -rf "$asking"
            }
            # Asks a server with `hooks` and the options given what the tab has to know.
            ask() {
              requests=(
                '\#(request(2, "hooks/list", #"{"cwds":["/"]}"#))'
                "{\"id\":3,\"method\":\"config/read\",\"params\":{\"cwd\":$(quote "$PWD")}}"
                '\#(request(4, "experimentalFeature/list", "{}"))'
              )
              converse 3 "${hooks[@]}" "${inherited[@]}" "$@"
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

            rows= roles=() added=() inherited=() trusted= remark=
            \#(trustPlaces)
            if [ -n "$flow" ]; then
              rows=$(cat "$flow/\#(CodexFlowHook.listName)" 2>/dev/null)
              for role in "$flow"/\#(FlowPlace.Kind.subagent.folder)/*.toml; do
                [ -f "$role" ] || continue
                role_name=${role##*/}
                roles+=(-c "agents.${role_name%.toml}={config_file=$(quote "$role")}")
              done
            fi
            # Leaves out what Codex does not start with, and all hooks when it takes them only one by one.
            find_refused() {
              began=$SECONDS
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
              kept=
              while IFS= read -r line <&3; do
                these=$(printf '%s\n' "$rows" | grep -F "$tab_key$line$tab_key")
                if [ $((SECONDS - began)) -lt \#(searchSeconds) ]; then
                  take_hooks "$these"
                  ask
                  takes "$these" || { refuse "$line" "$(why)"; continue; }
                fi
                kept+=$these$'\n'
              done 3< <(printf '%s\n' "$rows" | cut -f 3 | sort -u)
              take_hooks "$kept"
              ask "${roles[@]}"
              if takes "$kept"; then return; fi
              refuse '' "$(why)"
              take_hooks ''
              ask "${roles[@]}"
              takes ''
            }
            take_hooks "$rows"
            ask "${roles[@]}"
            takes "$rows" || find_refused
            \#(trustQuestion)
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
            if answer 3 | grep -q '"ownDocumentLimit":false'; then
              added+=(-c project_doc_max_bytes=\#(CodexServerOptions.projectDocumentBytes))
            fi
            if answer 4 | grep -q '"name":"\#(questionWindow)"'; then
              added+=(-c features.\#(questionWindow)=true)
              # Else Codex warns of it in every tab; of what the user turned on it goes on warning.
              answer 4 | grep -oE '"stage":"underDevelopment"[^}]*' | grep -q '"enabled":true,"defaultEnabled":false' \
                || added+=(-c suppress_unstable_features_warning=true)
            fi
            # An option Codex does not know would keep it from starting.
            if [ ${#added[@]} -gt 0 ]; then
              ask "${added[@]}"
              [ -n "$(answer 2)" ] || added=()
            fi
            """#
    }

    /// Codex looks for an answer about the folder itself, its repository and, for a worktree, the main folder of that.
    ///
    /// A workspace of a folder of several repositories is in none, so the server is told the answer about that folder.
    private static let trustPlaces = #"""
        folder=$(pwd -P) inherits=
        repository=${folder%/}
        while [ -n "$repository" ] && [ ! -e "$repository/.git" ]; do repository=${repository%/*}; done
        if [ -n "$repository" ]; then
          trust_folder=$repository
          if [ -f "$repository/.git" ]; then
            git_folder=$(sed -n 's/^gitdir: *//p' "$repository/.git" | head -n 1)
            case $git_folder in /*) ;; *) git_folder=$repository/$git_folder ;; esac
            case $git_folder in
              */.git/worktrees/*) trust_folder=$(cd -P "${git_folder%/worktrees/*}/.." 2>/dev/null && pwd -P) ;;
            esac
            [ -n "$trust_folder" ] || trust_folder=$repository
          fi
        else
          trust_folder=$(cd -P "${\#(WorkspaceEnvironment.groupProject):-$folder}" 2>/dev/null && pwd -P)
          [ -n "$trust_folder" ] || trust_folder=$folder
          [ "$trust_folder" = "$folder" ] || inherits=1
        fi
        trust_keys=$(for place in "$PWD" "$folder" "$repository" "$trust_folder"; do
          [ -z "$place" ] || printf '%s:{"trust_level":"\n' "$(quote "$place")"
        done)
        """#

    /// `codex --remote` never asks whether to trust the folder and takes it for an untrusted one.
    private static let trustQuestion = #"""
        trust_level() { answer 3 | sed -n 's/.*"trust":"\([a-z]*\)".*/\1/p'; }
        # Whether the path is shown as it is: a control character would drive the terminal, one of direction hide the name.
        is_plain() {
          [ "$folder" -ef "$PWD" ] || return 1
          ! printf '%s' "$PWD$trust_folder" | LC_ALL=C tr '\n' '\001' \
            | LC_ALL=C grep -qE $'[\001-\037\177]|\302[\200-\237]|\342\200[\216\217\250-\256]|\342\201[\246-\251]'
        }
        leave_question() {
          printf '\033[?25h\033[?1049l'
          stty "$terminal" 2>/dev/null
        }
        # Takes what waits to be read, and tells whether there was any.
        drain() {
          drained=1
          stty min 0 time 1
          while [ "$(dd bs=1024 count=1 2>/dev/null | wc -c)" -gt 0 ]; do drained=0; done
          stty min 1 time 0
          return $drained
        }
        # Sets `level` to the person's answer. Each key is one read, so an arrow is told from Esc; one that more comes with
        # is the end of a pasted text.
        ask_trust() {
          terminal=$(stty -g)
          trap 'leave_question; drop_records' EXIT
          stty -icanon -echo -icrnl
          # What was typed before the question is no answer to it.
          drain
          printf '%s' "$$" >"$record.asking"
          printf '\033[?1049h\033[?25l\033[H\033[2J\n  \033[1m%s\033[m\n  %s\n\n  %s\n\n\0337' \
            "\#(trustTitle)" "$trust_folder" \
            "Codex can read, edit and run files here, and use the project's .codex settings."
          level=trusted
          while :; do
            if [ "$level" = trusted ]; then
              printf '\0338\033[J\033[36m› %s\033[m\n  %s' '1. Trust and continue' '2. Continue without trust'
            else
              printf '\0338\033[J  %s\n\033[36m› %s\033[m' '1. Trust and continue' '2. Continue without trust'
            fi
            key=$(dd bs=16 count=1 2>/dev/null; printf .)
            if [ "$key" != . ] && drain; then continue; fi
            case ${key%.} in
              '') exit 1 ;;
              $'\033[A' | $'\033OA') level=trusted ;;
              $'\033[B' | $'\033OB') level=untrusted ;;
              1) level=trusted; break ;;
              2 | $'\033') level=untrusted; break ;;
              $'\r' | $'\n') break ;;
            esac
          done
          leave_question
          rm -f "$record.asking"
          trap - EXIT
        }
        save_trust() {
          requests=("{\"id\":5,\"method\":\"config/value/write\",\"params\":{\"keyPath\":$(
            quote "projects.$(quote "$trust_folder").trust_level"
          ),\"value\":\"$level\",\"mergeStrategy\":\"upsert\"}}")
          converse 1
          is_saved=$(answer 5)
          ask "${roles[@]}"
          [ -n "$is_saved" ]
        }
        level=$(trust_level)
        if [ -z "$level" ] && [ -n "$asks_trust" ] && [ -n "$(answer 3)" ] && [ -t 0 ] && [ -t 1 ]; then
          if ! is_plain; then
            remark="Codex runs without trust here: the path of this folder has characters that can't be shown."
          else
            ask_trust
            if ! save_trust; then
              level=
              remark="Codex didn't save your answer: this tab runs without trust, and the next one asks again."
            elif [ -z "$(answer 3)" ]; then
              remark="Codex saved your answer, but can't read the .codex settings of this folder."
            fi
          fi
        fi
        if [ -n "$inherits" ] && [ "$level" = trusted ]; then
          inherited=(-c "projects={$(quote "$folder")={trust_level=\"trusted\"}}")
          ask "${roles[@]}"
        fi
        """#

    static let trusted = "trusted"
    static let trustTitle = "Trust this folder?"

    private static let searchSeconds = 15

    /// Lets Codex ask in its own window outside of its plan mode, in the version that has it.
    private static let questionWindow = "default_mode_request_user_input"
}
