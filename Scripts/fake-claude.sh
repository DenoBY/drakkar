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
# or `Edit refused: <reason>`.
#
# A line `start` sends the SessionStart hook to DRAKKAR_HOOK_URL, as claude's
# hook does when a session starts, and prints `Context: ` and the context
# Drakkar adds, or `Context: none`.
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
# A line `args <file>` writes the arguments it was started with to <file>, one a line.
#
# A line holding the Esc byte prints `Esc received.`: the terminal let the key through.
#
# A line `/exit` ends it with status 0, as claude's command does. A line `fail <status>` prints
# `Fake claude failed.` and ends it with that status, as a claude that cannot start does.
#
# The scenarios look for these texts (FakeClaude in
# Sources/Drakkar/Debug/Scenarios/Scenarios.swift); change both together.
session=fake
settings=
previous=
esc=$(printf '\033')
for argument in "$@"; do
    [ "$previous" = --session-id ] && session=$argument
    [ "$previous" = --settings ] && settings=$argument
    previous=$argument
done
printf '\033[38;5;173m*\033[0m Fake claude is ready\n> '
while IFS= read -r line; do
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
        if [ -n "$reason" ]; then
            printf 'Edit refused: %s\n' "$reason"
        else
            printf 'Edit allowed.\n'
        fi
        printf 'Fake claude: done.\n> '
        ;;
    start)
        body=$(printf '{"hook_event_name":"SessionStart","session_id":"%s","cwd":"%s","source":"startup"}' \
            "$session" "$PWD")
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
