#!/bin/sh
# Stands in for claude in the end-to-end scenarios (Scripts/scenarios.sh): an
# interactive program that prints a prompt, reads lines and answers each with
# the same text, and runs until its terminal goes away. No network, no hooks;
# the arguments Drakkar passes (--session-id, --settings, ...) are ignored.
#
# A line `mcp <tool> <json arguments>` calls a tool of Drakkar's MCP server
# with the pane's DRAKKAR_HOOK_URL, DRAKKAR_TOKEN and DRAKKAR_AGENT_ID, as
# claude does, and prints the tool's text.
#
# A line `edit <tool> <path>` sends the PreToolUse hook of that file-editing
# tool to DRAKKAR_HOOK_URL, as claude's hook does, and prints `Edit allowed.`
# or `Edit refused: <reason>`. The PreToolUse hooks of its --plugin-dir folders
# run after it, each command by sh as claude runs it; exit 2 refuses the edit.
#
# A line `start` sends the SessionStart hook to DRAKKAR_HOOK_URL, as claude's
# hook does when a session starts, or goes on when it was started with --resume,
# and prints `Context: ` and the context Drakkar adds, or `Context: none`.
#
# A line `bg <command>` leaves <command> running as claude's Bash tool does with
# `<command> &`: a shell starts it in a process group of its own and exits, so
# launchd keeps it, with the pane's environment. It prints `Left running: ` and
# the pids of the group's first and last process.
#
# A line `stop` runs the Stop command hook of the --settings file in the
# background, as claude runs an async one, and prints `Woken: <its stderr>`
# when it exits 2, as claude wakes the agent with it, or `Not woken.`.
#
# A line `run <command>` is a turn whose Bash tool asks leave for <command>: it sends the PermissionRequest hook to
# DRAKKAR_HOOK_URL and to `/ask` beside it, prints `Allow <command>? (y)` and takes the first answer, the reply of `/ask`
# or a line. Allowed, it prints `Ran <command>.` without running it, and sends PostToolUse and Stop. Denied, it prints
# `Refused: <message>` and goes on to Stop; with `interrupt`, or at a line holding the Esc byte, it prints `Interrupted.`
# and sends no hook, as claude. An empty reply leaves the question to the terminal. With CLAUDE_CONFIG_DIR set it notes
# in claude's session registry there whether it works, waits or is idle, which alone tells of an interrupted turn.
# The command `hold <file>`, once allowed, prints `Running hold <file>.` first and goes on until <file> is there.
#
# A line `child <command>` is `run` in a background subagent, after the turn that started it ended: the question shows
# only once `/ask` left it to the terminal, Esc refuses the command alone, and `interrupt` ends the subagent, which prints
# `Child ended.` and sends no hook; else it sends SubagentStop, and the agent wakes to a turn of its own.
#
# A line `args <file>` writes the arguments it was started with to <file>, one a line.
#
# The marks of a bracketed paste and ^S, which sets a text left at claude's prompt aside, are no part of a line.
#
# A line holding the Esc byte prints `Esc received.`: the terminal let the key through.
#
# A line `/exit` ends it with status 0, as claude's command does. A line `fail <status>` prints
# `Fake claude failed.` and ends it with that status, as a claude that cannot start does.
#
# The scenarios look for these texts (FakeClaude in
# Sources/Drakkar/Debug/Scenarios/Scenarios.swift); change both together.
#
# `--version` prints FAKE_CLAUDE_VERSION, by default a version new enough for every flag; a set but
# empty one prints nothing and fails, as a claude that cannot tell.
#
# `auth status --json` answers as claude does: signed in, or signed out with status 1 when
# FAKE_CLAUDE_SIGNED_OUT is set.
#
# `-p --input-format stream-json` answers the requests on stdin, `initialize` with the models claude's picker offers and
# `get_settings` with the one it applies, and ends: none of the variables below touches it.
#
# `-p` reads the prompt from stdin to its end and answers in stream-json, as claude does:
# - FAKE_CLAUDE_RECORD=<folder> keeps what it got: `args` (one a line), `stdin`, `env`, `cwd`, and a copy
#   of what lives only as long as the run: `mcp-config` with `mcp-config-mode`, `plugin-files`, and `settings`
#   when `--settings` names a file;
# - `--include-partial-messages` sends the usual text in pieces first, as `stream_event` text deltas: up to its
#   first `: `, then the rest;
# - FAKE_CLAUDE_TEXT=<text> is the usual text in place of `Fake claude: done.`;
# - FAKE_CLAUDE_OUTPUT=<file> is printed in place of the usual init, text and successful result;
# - FAKE_CLAUDE_STATUS=<n> is its exit status, FAKE_CLAUDE_STDERR=<text> goes to stderr;
# - FAKE_CLAUDE_HANG=1 keeps it running after the output, until it is stopped.
# - FAKE_CLAUDE_COMMANDS=<file> runs each line of <file> as claude's Bash tool, one by one, before the usual
#   text: in a Seatbelt sandbox built from `sandbox.filesystem` of --settings when its `sandbox.enabled` is true
#   (each allowWrite, then each denyWrite, so a deny wins, as in claude), plainly otherwise; each line is
#   reported as text `Command ok: <line>` or `Command refused: <line>`.
session=fake
settings=
previous=
headless=
resume=
mcp_config=
plugin=
plugins=
partial=
asked=
esc=$(printf '\033')
if [ "${1-}" = auth ] && [ "${2-}" = status ]; then
    if [ -n "${FAKE_CLAUDE_SIGNED_OUT:-}" ]; then
        printf '{"loggedIn":false,"authMethod":"none"}\n'
        exit 1
    fi
    printf '{"loggedIn":true,"authMethod":"claude.ai"}\n'
    exit 0
fi
for argument in "$@"; do
    [ "$previous" = --session-id ] && session=$argument
    [ "$previous" = --settings ] && settings=$argument
    [ "$previous" = --resume ] && resume=$argument
    [ "$previous" = --mcp-config ] && mcp_config=$argument
    [ "$previous" = --plugin-dir ] && plugin=$argument && plugins="$plugins$argument
"
    [ "$previous" = --input-format ] && asked=1
    [ "$argument" = -p ] && headless=1
    [ "$argument" = --include-partial-messages ] && partial=1
    if [ "$argument" = --version ]; then
        [ -n "${FAKE_CLAUDE_VERSION-2.1.317}" ] || exit 1
        printf '%s (Claude Code)\n' "${FAKE_CLAUDE_VERSION-2.1.317}"
        exit 0
    fi
    previous=$argument
done
# Drakkar takes only a UUID for a session id: a resume goes on in its session, anything else gets a new one.
[ "$session" != fake ] || session=${resume:-$(/usr/bin/uuidgen | /usr/bin/tr '[:upper:]' '[:lower:]')}
# The value at <key path> of the --settings JSON: a count for an array.
json() {
    printf '%s' "$settings" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null
}
if [ -n "$asked" ]; then
    while IFS= read -r question; do
    case $question in
        *'"subtype":"initialize"'*)
            models='{"value":"default","displayName":"Default (recommended)"}'
            models="$models,"'{"value":"opus","displayName":"Opus 5.6","resolvedModel":"claude-opus-5-6"}'
            models="$models,"'{"value":"fable","displayName":"Fable 5.2"},{"value":"sonnet","displayName":"Sonnet 5.6"}'
            models="$models,"'{"value":"claude-opus-5","displayName":"Opus 5","overflow":true}'
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"models":[%s]}}}\n' "$models"
            ;;
        *'"subtype":"get_settings"'*)
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"settings","response":{"applied":{"model":"claude-opus-5-6"}}}}\n'
            ;;
    esac
    done
    exit 0
fi
if [ -n "$headless" ]; then
    if [ -n "${FAKE_CLAUDE_RECORD:-}" ]; then
        /bin/cat >"$FAKE_CLAUDE_RECORD/stdin"
        printf '%s\n' "$@" >"$FAKE_CLAUDE_RECORD/args"
        /usr/bin/env >"$FAKE_CLAUDE_RECORD/env"
        pwd -P >"$FAKE_CLAUDE_RECORD/cwd"
        if [ -n "$mcp_config" ]; then
            /bin/cp "$mcp_config" "$FAKE_CLAUDE_RECORD/mcp-config"
            /usr/bin/stat -f %Lp "$mcp_config" >"$FAKE_CLAUDE_RECORD/mcp-config-mode"
        fi
        if [ -n "$plugin" ]; then
            (cd "$plugin" && /usr/bin/find . -type f | /usr/bin/sort) >"$FAKE_CLAUDE_RECORD/plugin-files"
        fi
        [ ! -f "$settings" ] || /bin/cp "$settings" "$FAKE_CLAUDE_RECORD/settings"
    else
        /bin/cat >/dev/null
    fi
    # The sandbox below reads the settings as claude does, from the file `--settings` names too.
    [ ! -f "$settings" ] || settings=$(/bin/cat "$settings")
    [ -z "${FAKE_CLAUDE_STDERR:-}" ] || printf '%s\n' "$FAKE_CLAUDE_STDERR" >&2
    if [ -n "${FAKE_CLAUDE_OUTPUT:-}" ]; then
        /bin/cat "$FAKE_CLAUDE_OUTPUT"
    else
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n' "$session"
        if [ -n "${FAKE_CLAUDE_COMMANDS:-}" ]; then
            profile=
            if [ "$(json sandbox.enabled)" = true ]; then
                profile='(version 1)(allow default)'
                for rule in allow:allowWrite deny:denyWrite; do
                    index=0
                    count=$(json "sandbox.filesystem.${rule#*:}")
                    while [ "$index" -lt "${count:-0}" ]; do
                        path=$(json "sandbox.filesystem.${rule#*:}.$index")
                        profile="$profile(${rule%%:*} file-write* (subpath \"$path\"))"
                        index=$((index + 1))
                    done
                done
            fi
            while IFS= read -r command || [ -n "$command" ]; do
                if [ -n "$profile" ]; then
                    /usr/bin/sandbox-exec -p "$profile" /bin/sh -c "$command" </dev/null >/dev/null 2>&1
                else
                    /bin/sh -c "$command" </dev/null >/dev/null 2>&1
                fi
                if [ $? -eq 0 ]; then outcome=ok; else outcome=refused; fi
                text=$(printf 'Command %s: %s' "$outcome" "$command" | /usr/bin/sed 's/[\\"]/\\&/g')
                printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"%s"}]},"session_id":"%s"}\n' "$text" "$session"
            done <"$FAKE_CLAUDE_COMMANDS"
        fi
        text=$(printf '%s' "${FAKE_CLAUDE_TEXT:-Fake claude: done.}" | /usr/bin/sed 's/[\\"]/\\&/g')
        if [ -n "$partial" ]; then
            delta() {
                printf '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"%s"}},"session_id":"%s"}\n' "$1" "$session"
            }
            first=${text%%": "*}
            if [ "$first" = "$text" ]; then
                delta "$text"
            else
                delta "$first: "
                delta "${text#*": "}"
            fi
        fi
        printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"%s"}]},"session_id":"%s"}\n' "$text" "$session"
        printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"%s","usage":{"input_tokens":1,"output_tokens":1},"permission_denials":[]}\n' "$text" "$session"
    fi
    if [ -n "${FAKE_CLAUDE_HANG:-}" ]; then
        /bin/sleep 600
    fi
    exit "${FAKE_CLAUDE_STATUS:-0}"
fi
# What the plugins' PreToolUse hooks for <tool> say against <body>, empty when none refuses it.
plugin_refusal() {
    printf '%s' "$plugins" | while IFS= read -r folder; do
        hooks="$folder/hooks/hooks.json"
        index=0
        while command=$(/usr/bin/plutil -extract "hooks.PreToolUse.$index.hooks.0.command" raw -o - "$hooks" 2>/dev/null); do
            matcher=$(/usr/bin/plutil -extract "hooks.PreToolUse.$index.matcher" raw -o - "$hooks" 2>/dev/null) || matcher=$1
            index=$((index + 1))
            case "|$matcher|" in *"|$1|"*) ;; *) continue ;; esac
            said=$(printf '%s' "$2" | CLAUDE_PLUGIN_ROOT=$folder CLAUDE_PROJECT_DIR=$PWD /bin/sh -c "$command" 2>&1 >/dev/null)
            if [ $? -eq 2 ]; then
                printf '%s\n' "$said"
                return
            fi
        done
    done
}
headers() {
    printf 'X-Drakkar-Token: %s\nX-Drakkar-Agent: %s\n' "${DRAKKAR_TOKEN:-}" "${DRAKKAR_AGENT_ID:-}"
}
# Sends the hook <event> with the JSON <fields>.
hook() {
    headers | /usr/bin/curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -H @- --data \
        "$(printf '{"hook_event_name":"%s","session_id":"%s","cwd":"%s"%s}' "$1" "$session" "$PWD" "$2")" \
        "${DRAKKAR_HOOK_URL:-}"
}
register() {
    [ -n "${CLAUDE_CONFIG_DIR:-}" ] || return 0
    /bin/mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
    printf '{"pid":%s,"sessionId":"%s","status":"%s","statusUpdatedAt":%s}' "$$" "$session" "$1" \
        "$(($(/bin/date +%s%N) / 1000000))" >"$CLAUDE_CONFIG_DIR/sessions/.$$" &&
        /bin/mv "$CLAUDE_CONFIG_DIR/sessions/.$$" "$CLAUDE_CONFIG_DIR/sessions/$$.json"
}
# Asks leave for the call with the JSON <fields>; sets `answer` to allow, deny or interrupt, and `message`.
ask() {
    reply=$(/usr/bin/mktemp -d -t fake-claude)/reply
    answer=
    message='The user declined it.'
    hook PermissionRequest "$1"
    [ -n "$child" ] || register waiting
    (
        headers | /usr/bin/curl -s -o "$reply" -X POST -H 'Content-Type: application/json' -H @- --data \
            "$(printf '{"hook_event_name":"PermissionRequest","session_id":"%s","cwd":"%s"%s}' "$session" "$PWD" "$1")" \
            "${DRAKKAR_HOOK_URL%/hook}/ask"
        # Gone once the window answered.
        [ ! -d "${reply%/*}" ] || : >"$reply.done"
    ) 2>/dev/null &
    asking=$!
    [ -n "$child" ] || printf 'Allow %s? (y)\n' "$command"
    while [ -z "$answer" ]; do
        if [ -e "$reply.done" ]; then
            /bin/rm "$reply.done"
            answer=$(/usr/bin/plutil -extract hookSpecificOutput.decision.behavior raw -o - "$reply" 2>/dev/null) || answer=
            [ -z "$answer" ] ||
                message=$(/usr/bin/plutil -extract hookSpecificOutput.decision.message raw -o - "$reply" 2>/dev/null)
            stops=$(/usr/bin/plutil -extract hookSpecificOutput.decision.interrupt raw -o - "$reply" 2>/dev/null)
            [ "$answer$stops" != denytrue ] || answer=interrupt
            [ -n "$answer" ] || [ -z "$child" ] || printf 'Allow %s? (y)\n' "$command"
            continue
        fi
        # A second at a time: the reply may come meanwhile. The sh of macOS is bash, which has `-t`.
        # shellcheck disable=SC3045
        IFS= read -r -t 1 typed || continue
        case $typed in
        y) answer=allow ;;
        *"$esc"*)
            if [ -n "$child" ]; then answer=deny; else answer=interrupt; fi
            # claude hangs up on the hook of a question denied in its window, and leaves that of an allowed one.
            /usr/bin/pkill -P "$asking" curl
            ;;
        esac
    done
    /bin/rm -rf "${reply%/*}"
}
# The turn of `run`, or that of the subagent <child>.
leave() {
    given=$(printf '%s' "$command" | /usr/bin/sed 's/[\\"]/\\&/g')
    call=$(printf '%s,"tool_name":"Bash","tool_input":{"command":"%s"}' "$child" "$given")
    ask "$call"
    case $answer in
    allow)
        [ -n "$child" ] || register busy
        case $command in
        "hold "*)
            printf 'Running %s.\n' "$command"
            until [ -e "${command#hold }" ]; do /bin/sleep 0.1; done
            ;;
        esac
        hook PostToolUse "$call"
        printf 'Ran %s.\n' "$command"
        ;;
    deny) printf 'Refused: %s\n' "$message" ;;
    esac
}
# claude reads its keys raw: ^S would stop the terminal of a program that does not.
/bin/stty -ixon 2>/dev/null
printf '\033[38;5;173m*\033[0m Fake claude is ready\n> '
while IFS= read -r line; do
    line=$(printf '%s' "$line" | LC_ALL=C /usr/bin/sed "s/$(printf '\023')//g; s/$esc\\[20[01]~//g")
    case $line in
    *"$esc"*)
        printf 'Esc received.\nFake claude: done.\n> '
        ;;
    /exit)
        exit 0
        ;;
    "args "*)
        printf '%s\n' "$@" >"${line#args }"
        printf 'Fake claude: done.\n> '
        ;;
    "env "*)
        printf 'Env %s: %s\n' "${line#env }" "$(/usr/bin/printenv "${line#env }" || echo unset)"
        printf 'Fake claude: done.\n> '
        ;;
    "fail "*)
        printf 'Fake claude failed.\n'
        exit "${line#fail }"
        ;;
    "edit "*)
        rest=${line#edit }
        tool=${rest%% *}
        file=${rest#"$tool" }
        body=$(printf '{"hook_event_name":"PreToolUse","session_id":"%s","cwd":"%s","tool_name":"%s","tool_input":{"file_path":"%s"}}' \
            "$session" "$PWD" "$tool" "$file")
        reason=$(printf 'X-Drakkar-Token: %s\nX-Drakkar-Agent: %s\n' "${DRAKKAR_TOKEN:-}" "${DRAKKAR_AGENT_ID:-}" |
            /usr/bin/curl -s -X POST -H 'Content-Type: application/json' -H @- --data "$body" "${DRAKKAR_HOOK_URL:-}" |
            /usr/bin/plutil -extract hookSpecificOutput.permissionDecisionReason raw -o - - 2>/dev/null)
        [ -n "$reason" ] || reason=$(plugin_refusal "$tool" "$body")
        if [ -n "$reason" ]; then
            printf 'Edit refused: %s\n' "$reason"
        else
            printf 'Edit allowed.\n'
        fi
        printf 'Fake claude: done.\n> '
        ;;
    start)
        source=startup
        [ -z "$resume" ] || source=resume
        body=$(printf '{"hook_event_name":"SessionStart","session_id":"%s","cwd":"%s","source":"%s"}' \
            "$session" "$PWD" "$source")
        context=$(printf 'X-Drakkar-Token: %s\nX-Drakkar-Agent: %s\n' "${DRAKKAR_TOKEN:-}" "${DRAKKAR_AGENT_ID:-}" |
            /usr/bin/curl -s -X POST -H 'Content-Type: application/json' -H @- --data "$body" "${DRAKKAR_HOOK_URL:-}" |
            /usr/bin/plutil -extract hookSpecificOutput.additionalContext raw -o - - 2>/dev/null)
        printf 'Context: %s\n' "${context:-none}"
        printf 'Fake claude: done.\n> '
        ;;
    stop)
        command=$(/usr/bin/plutil -extract hooks.Stop.0.hooks.1.command raw -o - "$settings" 2>/dev/null)
        (
            woken=$(printf '{"hook_event_name":"Stop","session_id":"%s"}' "$session" |
                /bin/sh -c "$command" 2>&1 >/dev/null)
            if [ $? -eq 2 ]; then
                printf '\nWoken: %s\n> ' "$woken"
            else
                printf '\nNot woken.\n> '
            fi
        ) &
        printf 'Fake claude: done.\n> '
        ;;
    "bg "*)
        pids=$(/bin/sh -c "set -m; ${line#bg } >/dev/null & echo \$(jobs -p) \$!" </dev/null 2>/dev/null)
        printf 'Left running: %s\n' "$pids"
        printf 'Fake claude: done.\n> '
        ;;
    "run "*)
        command=${line#run }
        child=
        hook UserPromptSubmit ',"prompt":"run"'
        register busy
        leave
        if [ "$answer" = interrupt ]; then
            printf 'Interrupted.\n> '
        else
            hook Stop ',"last_assistant_message":"Done.","background_tasks":[]'
            printf 'Fake claude: done.\n> '
        fi
        register idle
        ;;
    "child "*)
        command=${line#child }
        kid=a$(/usr/bin/uuidgen | /usr/bin/tr -dc '[:alnum:]' | /usr/bin/cut -c 1-16 | /usr/bin/tr '[:upper:]' '[:lower:]')
        child=$(printf ',"agent_id":"%s","agent_type":"general-purpose"' "$kid")
        running=$(printf '[{"id":"%s","type":"subagent","status":"running"}]' "$kid")
        hook UserPromptSubmit ',"prompt":"child"'
        hook Stop ',"last_assistant_message":"Started.","background_tasks":'"$running"
        printf 'Started a subagent.\n'
        leave
        if [ "$answer" = interrupt ]; then
            printf 'Child ended.\n'
        else
            hook SubagentStop "$child"',"background_tasks":'"$running"
        fi
        hook UserPromptSubmit ',"prompt":"<task-notification>\n<task-id>'"$kid"'</task-id>\n<status>completed</status>\n</task-notification>"'
        hook Stop ',"last_assistant_message":"Done.","background_tasks":[]'
        printf 'Fake claude: done.\n> '
        ;;
    "mcp "*)
        rest=${line#mcp }
        tool=${rest%% *}
        arguments=${rest#"$tool"}
        [ -n "${arguments# }" ] || arguments='{}'
        body=$(printf '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"%s","arguments":%s}}' \
            "$tool" "$arguments")
        # The headers go through stdin (printf is a builtin): the token never shows in ps.
        printf 'X-Drakkar-Token: %s\nX-Drakkar-Agent: %s\n' "${DRAKKAR_TOKEN:-}" "${DRAKKAR_AGENT_ID:-}" |
            /usr/bin/curl -s -X POST -H 'Content-Type: application/json' -H @- \
                --data "$body" "${DRAKKAR_HOOK_URL%/hook}/mcp" |
            /usr/bin/plutil -extract result.content.0.text raw -o - -
        printf '\nFake claude: done.\n> '
        ;;
    *)
        printf 'Fake claude: done.\n> '
        ;;
    esac
done
