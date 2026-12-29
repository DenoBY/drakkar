#!/bin/sh
# Stands in for OpenAI's codex 0.180.0 in the end-to-end scenarios (Scripts/scenarios.sh): the app-server and
# the window Drakkar runs beside it, with codex's hooks, socket messages and exit behaviour. No network. The program is fake-codex.py; the shapes are copied from a real 0.180.0.
#
# `--version` prints FAKE_CODEX_VERSION, by default 0.180.0; a set but empty one prints nothing and fails.
#
# `login status` exits with 1 while FAKE_CODEX_SIGNED_OUT is set; `account/read` then needs an OpenAI account.
# A `fake-login.json` in $HOME, else in its CODEX_HOME, tells it instead, `{}` for no one;
# `login --with-api-key`, `login --device-auth` and `logout` write it. `--device-auth` prints a page and the code FAKE-C0DE1 and waits until the file says
# `"entered": true`; with `"refused": true` OpenAI answers it 403. `"revoked": true` beside an account is a sign-in
# OpenAI takes no more: `login status` still says yes, `account/rateLimits/read` fails.
# With FAKE_CODEX_REFUSES_HOOKS set no hook is trusted, whatever hashes it gets.
# FAKE_CODEX_UNFINISHED=<name> is an under-development feature the user turned on.
# With FAKE_CODEX_MOST_HOOKS=<n> it does not start with more hooks than that.
# FAKE_CODEX_WITHOUT=<method> is a request it does not know, as an older codex.
# Every folder is trusted, unless CODEX_HOME has a `fake-trust.json`: that holds the answers by folder, `{}` for none, and
# takes those of `config/value/write` while it can be written. `config/read` fails for a trusted folder whose
# `.codex/config.toml` has no `=`.
#
# `[-c k=v]... app-server` speaks JSON-RPC on stdin and stdout, one message a line, until stdin ends:
# `initialize`, `hooks/list` with codex's own hashes, `config/read`, `config/value/write`, `experimentalFeature/list`, `model/list`, and the other requests
# below.
#
# Conversations with a prompt are kept in `sessions/` of CODEX_HOME, else `$HOME/.codex`, never in the user's own
# folder: `rollout-<time>-<id>.jsonl`, each line the whole thread as thread/read tells it, the last one counts;
# a line without a `source`, such as the settings the real one keeps, is no thread.
# thread/list, thread/read, thread/turns/list (full items only), thread/name/set, thread/resume with a `cwd`, thread/delete, thread/archive and
# thread/unarchive work on them. One whose prompt begins with `stays` cannot be resumed there.
#
# `[-c k=v]... app-server --listen unix://<path>` speaks the same over WebSocket to any number of clients:
# thread/loaded/list, thread/read, thread/settings/update, skills/extraRoots/set, hooks/list, config/read (no server of
# the user's), account/rateLimits/read, thread/turns/list, turn/steer, turn/start, thread/queue/start.
# An unknown method gets error -32601. Every client that sent `initialize` sees thread/started, thread/status/changed and the requests of
# a subagent; those of a conversation reach who sent thread/resume, the open ones once more. The first answer counts,
# and serverRequest/resolved tells of it. Hooks come as `-c hooks.<Event>=[...]` and run only with their hash in
# `-c hooks.state={...}`;
# an unknown event, key or type is refused at the start, as codex does. A file of `-c agents.<name>={config_file=...}`
# that is missing or has an unknown field is told by configWarning and left out.
#
# `[resume <id>|fork <id>] [prompt] --remote unix://<path>` is the window. It prints `Fake codex`, the thread id and
# the prompt `› `, and sets the terminal up for lines itself, as the real one does for its keys. Any id can be resumed. When the server goes away it prints `Connection lost.` and stays until
# `/exit`, a signal or the end of its terminal, as the real one does. Closing it runs no hook.
#
# `queue --remote unix://<path> --thread <id> --message <text>` prints `Queued message <uuid> for thread <id>.`; the
# text is taken as a typed line once the running turn ends, after an interrupted one once a line is typed or a client sends
# turn/start or thread/queue/start.
#
# `exec [resume <id>] [options] -` answers the question on stdin as `codex exec --json` does, a remark and a command
# first: FAKE_CODEX_TEXT, by default `Fake codex: ` and the question's last line. FAKE_CODEX_RECORD=<folder> keeps its
# `args`, one a line, and `stdin`. A line of the question may be instead:
# - `mcp <tool> <json arguments>`: calls the tool of the server `drakkar` of `-c mcp_servers.drakkar={...}`;
# - `try <command>`: gives the command to the PreToolUse hooks, prints it as run or as a refused call, never runs it.
#
# The first turn of a session runs SessionStart and prints `Context: ` and the context Drakkar adds, or
# `Context: none`. Every turn runs UserPromptSubmit and, unless interrupted or failed, Stop; a Stop that blocks goes
# on with `Fake codex: <reason>` and a second Stop. A hook that breaks prints `<Event> hook failed: <why>`.
#
# Lines that start a turn:
# - any other text answers `Fake codex: <text>`;
# - `work` prints `Working.` and goes on until a line `done`, which prints `Done.`;
# - `run <command>` asks `Allow <command>? (y)`; `y` prints `Ran <command>.` without running it, a client's `decline`
#   `Command declined: <command>`, its rule `Rule kept: <decision>` first, its `cancel` interrupts the turn as Esc does;
# - `patch <path>...` sends one apply_patch with all the files, writes none of them, and prints `Edit allowed.` or
#   `Edit refused: <reason>`;
# - `edit <path>...` is `patch` that asks `Allow edits of <path>, ...? (y)` first; declined it prints `Edit declined.`;
# - `question <text> = <option> | <option>[; <text> = ...]` prints `Question: <text> / <text> (y)` and waits; `y` takes the first
#   options; prints `Answers: <answer> / <answer>` as they came;
# - `aside <text>[ = <option> | <option>]` leaves the question in the window, prints `? <text>` and `Asked.`;
#   `aside working <text>...` goes on until `done` or a message steered into the turn, which prints `Heard: <message>`;
# - `plan <text>` ends with a plan of Plan mode, prints `Plan: <text>` and `Implement this plan?`, whose menu takes the
#   lines typed next: `1` or an empty one starts a turn with `Implement the plan.`, `3` or one with Esc prints `Stays in
#   Plan mode.`, any other does nothing;
# - `child <command>[ & <command>]` is `run` in a subagent, of all the commands at once: the child's thread waits for the
#   approval and every client gets the request; `y` prints `Child ran <command>.`, a `cancel` or Esc interrupts the child
#   alone, without a hook, and prints `Child interrupted.`;
#   `child <command> then work` goes on as `work` does once the subagent is done;
#   `child once <file> <command>` asks only once <file> is there;
# - `compact` prints `Compacted.`: the context is 20 000 tokens again, which only the session's file tells; an answer adds
#   30 000;
# - `fail` prints `Failed.`: the model request failed and the thread is in systemError;
# - `limit` does the same for a used up limit, which account/rateLimits/read then reports.
# A command a hook refuses prints `Command refused: <reason>`. While `work` or `run` waits, a line holding the Esc byte
# prints `Interrupted.`, and any other line is ignored.
#
# Lines that do not:
# - `/new` and `/clear` open another thread and print the banner again;
# - `/exit` runs SessionEnd and ends the window with status 0; `crash` ends the server with status 1;
# - `args <file>` writes the server's arguments to <file>, one a line, and prints `Arguments written.`;
# - `skills` prints the extra skill roots, one a line, or `No extra skills.`;
# - `trust` prints what the server knew of the folder as it started: `trusted`, `untrusted` or `not asked`;
# - `rights` prints the sandbox and the approval policy a client set with thread/settings/update;
# - `env <NAME>` prints `<NAME>=<value>` from the server's environment, or `<NAME> unset`.
#
# A client other than the window that answers a request makes the window print `Answered by a client: <name>`: without
# somebody who answers away from the window, Drakkar must leave the question to the person.
#
# As in the real one, a subagent's question stays in the window once a client answered it or its turn ended, and so does
# the menu of a plan once a client started a turn: each takes one typed line and prints `Closed an old question: <text>`.
# `resume` of a conversation the server runs opens another window on it, without a SessionStart: it has none of the old
# questions, asks what the conversation itself waits for again, and does not show those of a subagent that was there.
exec /usr/bin/env python3 "$(dirname "$0")/fake-codex.py" "$@"
