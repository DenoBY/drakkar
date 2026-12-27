#!/usr/bin/python3 -I
"""Claude Code, replayed, for the films and pictures of the scenarios (promo, site-shots).

Draws what Claude Code draws in its terminal (the welcome lines, the prompt, the spinner, tool calls, edits with
their diff, the edit question, a question to the user, the answer) and sends Drakkar the hooks a real session sends at
the same moments (SessionStart, UserPromptSubmit, PreToolUse, PermissionRequest, PostToolUse, Stop) and its status
line, and writes the session's transcript into CLAUDE_CONFIG_DIR, where Drakkar reads it, so every take is the same and
short. No network, no model.

What a session does is in the turns file of REPLAY_CLAUDE_TURNS: TURNS by where it runs, `<repository>:<branch>`, then
`<repository>:*`, then `<folder>`. A turn is a list of steps; a dict of turns picks the first whose key is in the prompt.
A prompt given after `--` plays at once, a prompt typed and sent with Return when the turn before ends. The reports
Drakkar wakes an agent with after its Stop play as a prompt too. A step `cue` waits for the file of its name in
REPLAY_CLAUDE_CUES: the film says when it goes on. Edits and writes change the files, so Drakkar sees the work.

`-p` answers with HEADLESS of the turns file, by the prompt read on stdin, else goes to REPLAY_CLAUDE_FALLBACK. With
`--include-partial-messages`, as a question of the Ask panel runs, it reads each file its answer names with a line and
streams the answer in pieces, in about three seconds.
"""
import difflib
import json
import os
import queue
import re
import runpy
import select
import signal
import subprocess
import sys
import termios
import threading
import time
import tty
import urllib.request
import uuid

VERSION = "2.1.337"

ORANGE = (215, 119, 87)
SHIMMER = (235, 159, 127)
GREY = (153, 153, 153)
RULE = (136, 136, 136)
LAVENDER = (177, 185, 249)
DASH = (80, 80, 80)
WHITE = (255, 255, 255)
GREEN = (78, 186, 101)
ACCEPT = (175, 135, 255)
ADDED_FG = (80, 200, 80)
ADDED_BG = (2, 40, 0)
REMOVED_FG = (220, 90, 90)
REMOVED_BG = (61, 1, 0)
CODE = (248, 248, 242)
PROMPT_BG = (55, 55, 55)
SPINNER = "·✢✳✶✻✽✻✶✳✢"

CONFIG = {}
if os.environ.get("REPLAY_CLAUDE_TURNS"):
    CONFIG = runpy.run_path(os.environ["REPLAY_CLAUDE_TURNS"])
MODEL = CONFIG.get("MODEL", "Opus 5.5")
MODEL_ID = CONFIG.get("MODEL_ID", "claude-opus-5-5")
PLAN = CONFIG.get("PLAN", "Claude Max")
TURNS = CONFIG.get("TURNS", {})
MODES = CONFIG.get("MODES", {})
HEADLESS = CONFIG.get("HEADLESS", {})
LIMITS = CONFIG.get("LIMITS")


class Interrupted(Exception):
    """A prompt came while a step waited without end: the turn gives way to it."""


# ---------------------------------------------------------------------------------------------------------------
# Drawing.


def color(rgb, background=False):
    return "\x1b[%d;2;%d;%d;%dm" % (48 if background else 38, rgb[0], rgb[1], rgb[2])


RESET = "\x1b[0m"
BOLD = "\x1b[1m"


class Line:
    """One line of the text: its parts with styles, and how it goes on when it wraps.

    A line longer than the pane goes on below, `hang` columns in, as Claude Code wraps it: after the last space that
    fits, else where the pane ends.
    """

    def __init__(self, hang=0, hang_style=""):
        self.parts = []
        self.width = 0
        self.hang = hang
        self.hang_style = hang_style
        self.fill_style = None

    def add(self, text, style=""):
        self.parts.append((style, text))
        self.width += len(text)
        return self

    def fill(self, columns, style=""):
        """Paints every row of the line to the pane's edge in `style`."""
        self.fill_style = style
        return self

    def rows(self, columns):
        """The rows of the screen the line takes in `columns`."""
        cells = [(style, letter) for style, text in self.parts for letter in text]
        hang = min(self.hang, columns // 2)
        rows, start = [], 0
        while True:
            room = columns - (hang if rows else 0)
            rest = cells[start:]
            if len(rest) > room:
                space = max((at for at in range(room // 2, room) if rest[at][1] == " "), default=None)
                rest = rest[:space + 1 if space is not None else room]
            row = [(self.hang_style, " " * hang)] if rows else []
            row += rest
            used = (hang if rows else 0) + len(rest)
            if self.fill_style is not None and used < columns:
                row.append((self.fill_style, " " * (columns - used)))
            rows.append(styled(row))
            start += len(rest)
            if start >= len(cells):
                return rows


def styled(cells):
    """`cells` of (style, text) as terminal text, each run of one style once."""
    out, style, run = [], None, ""
    for cell_style, text in cells:
        if cell_style != style:
            if run:
                out.append(style + run + (RESET if style else ""))
            style, run = cell_style, ""
        run += text
    if run:
        out.append(style + run + (RESET if style else ""))
    return "".join(out)


def wrap(text, width):
    lines = []
    for paragraph in text.split("\n"):
        lines.append("")
        indent = len(paragraph) - len(paragraph.lstrip(" "))
        for word in paragraph.strip(" ").split(" "):
            if lines[-1].strip() and len(lines[-1]) + 1 + len(word) > width:
                lines.append(" " * (indent + 2 if paragraph.lstrip().startswith("- ") else indent) + word)
            elif lines[-1].strip():
                lines[-1] += " " + word
            else:
                lines[-1] = " " * indent + word
    return lines


class Screen:
    def __init__(self, folder):
        self.folder = folder
        self.blocks = []
        self.live = None
        self.input = ""
        self.dialog = None
        self.mode = "accept"
        self.busy = False
        self.lock = threading.RLock()

    def size(self):
        try:
            size = os.get_terminal_size(sys.stdout.fileno())
            return max(size.columns, 40), max(size.lines, 10)
        except OSError:
            return 100, 30

    def header(self, columns):
        logo = [" ▐▛███▜▌", "▝▜█████▛▘", "  ▘▘ ▝▝"]
        first = Line().add(logo[0].ljust(11), color(ORANGE)).add("Claude Code", BOLD).add(" v" + VERSION, color(GREY))
        second = Line().add(logo[1].ljust(11), color(ORANGE)).add("%s · %s" % (MODEL, PLAN), color(GREY))
        third = Line().add(logo[2].ljust(11), color(ORANGE)).add(self.folder, color(GREY))
        return [first, second, third, Line()]

    def footer(self, columns):
        line = Line(hang=2).add("  ")
        if self.mode == "accept":
            line.add("⏵⏵ accept edits on", color(ACCEPT)).add(" (shift+tab to cycle)", color(GREY))
        else:
            line.add("⏸ manual mode on", color(GREY))
            if not self.busy:
                line.add(" · ? for shortcuts", color(GREY))
        if self.busy:
            line.add(" · esc to interrupt", color(GREY))
        else:
            effort = "◐ medium · /effort"
            if line.width + len(effort) + 2 < columns:
                line.add(" " * (columns - line.width - len(effort) - 1))
                line.add(effort, color(GREY))
        return line

    def render(self):
        with self.lock:
            columns, rows = self.size()
            width = columns - 1
            lines = self.header(width)
            for block in self.blocks:
                lines += block(width)
                lines.append(Line())
            if self.live:
                lines += self.live(width)
                lines.append(Line())
            cursor = None
            if self.dialog:
                lines += self.dialog(width)
            else:
                lines.append(Line().add("─" * width, color(RULE)))
                parts = typed_lines(self.input, max(width - 2, 10))
                for index, part in enumerate(parts):
                    lines.append(Line().add("❯ " if index == 0 else "  ", color(GREY) if self.busy else "").add(part))
                cursor = len(lines) - 1
                column = 3 + len(parts[-1])
                lines.append(Line().add("─" * width, color(RULE)))
                lines.append(self.footer(width))
            drawn, typed = [], cursor
            for index, line in enumerate(lines):
                if index == typed:
                    cursor = len(drawn)
                drawn += line.rows(width)
            if len(drawn) > rows:
                cut = len(drawn) - rows
                drawn = drawn[cut:]
                if cursor is not None:
                    cursor -= cut
            out = ["\x1b[?2026h\x1b[?25l\x1b[H"]
            for index, row in enumerate(drawn):
                out.append(row + RESET + "\x1b[K")
                if index < len(drawn) - 1:
                    out.append("\r\n")
            out.append("\x1b[J")
            if cursor is not None and cursor >= 0:
                out.append("\x1b[%d;%dH\x1b[?25h" % (cursor + 1, column))
            out.append("\x1b[?2026l")
            os.write(sys.stdout.fileno(), "".join(out).encode())


def typed_lines(text, room):
    """`text` as the prompt shows it while typed: broken after the last space that fits each line; a pasted text with
    lines in it as Claude Code shows it."""
    if "\n" in text:
        return ["[Pasted text #1 +%d lines]" % text.count("\n")]
    parts = []
    while len(text) >= room:
        cut = text.rfind(" ", 0, room) + 1 or room
        parts.append(text[:cut])
        text = text[cut:]
    return parts + [text]


def prompt_block(text):
    def draw(width):
        lines = []
        for index, part in enumerate(wrap(text, width - 4)):
            line = Line().add("❯ " if index == 0 else "  ", color(GREY, False) + color(PROMPT_BG, True))
            line.add(part, color(WHITE) + color(PROMPT_BG, True))
            lines.append(line.fill(width, color(PROMPT_BG, True)))
        return lines
    return draw


def tool_block(name, argument, state):
    """`state` holds `done` and `result`, filled in as the call ends."""
    def draw(width):
        dot = color(GREEN) if state.get("done") else color(GREY)
        lines = [Line(hang=2).add("⏺ ", dot).add(name, BOLD).add("(" + argument + ")")]
        if state.get("running"):
            lines.append(Line(hang=5).add("  ⎿  ", color(GREY)).add(state["running"], color(GREY)))
            lines.append(Line(hang=5).add("     (ctrl+b to run in background)", color(GREY)))
        elif state.get("result"):
            for index, part in enumerate(state["result"].split("\n")):
                lines.append(Line(hang=5).add("  ⎿  " if index == 0 else "     ", color(GREY)).add(part))
        return lines
    return draw


def diff_lines(rows, width, indent):
    lines = []
    for number, sign, code in rows:
        background = color(ADDED_BG, True) if sign == "+" else color(REMOVED_BG, True) if sign == "-" else ""
        line = Line(hang=indent + 6, hang_style=background).add(" " * indent)
        if sign == "+":
            line.add("%4d +" % number, color(ADDED_FG) + color(ADDED_BG, True))
            line.add(code, color(CODE) + color(ADDED_BG, True)).fill(width, color(ADDED_BG, True))
        elif sign == "-":
            line.add("%4d -" % number, color(REMOVED_FG) + color(REMOVED_BG, True))
            line.add(code, color(CODE) + color(REMOVED_BG, True)).fill(width, color(REMOVED_BG, True))
        else:
            line.add("%4d  " % number, "\x1b[2m").add(code)
        lines.append(line)
    return lines


def edit_block(path, summary, rows):
    def draw(width):
        lines = [Line(hang=2).add("⏺ ", color(GREEN)).add("Update", BOLD).add("(" + path + ")")]
        lines.append(Line(hang=5).add("  ⎿  ", color(GREY)).add(summary))
        return lines + diff_lines(rows, width, 6)
    return draw


def say_block(text):
    def draw(width):
        lines = []
        for index, part in enumerate(wrap(text, width - 2)):
            lines.append(Line().add("⏺ " if index == 0 else "  ", color(WHITE)).add(part))
        return lines
    return draw


def table_block(header, rows):
    """A Markdown table as Claude Code draws it: in a box, the header bold."""
    def draw(width):
        widths = [max(len(str(row[index])) for row in [header] + rows) for index in range(len(header))]

        def rule(left, middle, right):
            return Line().add("  " + left + middle.join("─" * (size + 2) for size in widths) + right, color(GREY))

        def cells(row, style):
            line = Line().add("  │", color(GREY))
            for index, cell in enumerate(row):
                line.add(" ").add(str(cell).ljust(widths[index]), style).add(" │", color(GREY))
            return line
        lines = [rule("┌", "┬", "┐"), cells(header, BOLD), rule("├", "┼", "┤")]
        for row in rows:
            lines.append(cells(row, ""))
        lines.append(rule("└", "┴", "┘"))
        return lines
    return draw


def feedback_block(text):
    def draw(width):
        lines = []
        for index, part in enumerate(text.split("\n")):
            lines.append(Line(hang=5).add("  ⎿  " if index == 0 else "     ", color(GREY)).add(part, color(GREY)))
        return lines
    return draw


def done_block(words):
    def draw(width):
        return [Line().add("✻ " + words, color(GREY))]
    return draw


def spinner_block(state):
    def draw(width):
        elapsed = time.time() - state["since"]
        frame = SPINNER[int(elapsed * 8) % len(SPINNER)]
        verb = state["verb"] + "…"
        shine = int(elapsed * 10) % (len(verb) + 6) - 3
        line = Line(hang=2).add(frame + " ", color(ORANGE))
        for index, letter in enumerate(verb):
            line.add(letter, color(SHIMMER if abs(index - shine) <= 1 else ORANGE))
        tokens = state["tokens"] + int(elapsed * 38)
        amount = "%.1fk" % (tokens / 1000) if tokens >= 1000 else str(tokens)
        line.add(" (%ds · ↓ %s tokens)" % (int(elapsed) + state["offset"], amount), color(GREY))
        return [line]
    return draw


def question_block(path, rows, choice):
    def draw(width):
        name = os.path.basename(path)
        lines = [Line().add("─" * width, color(LAVENDER)), Line().add(" ").add("Edit file", BOLD)]
        lines.append(Line(hang=1).add(" " + path, color(GREY)))
        lines.append(Line().add("╌" * width, color(DASH)))
        lines += diff_lines(rows, width, 1)
        lines.append(Line().add("╌" * width, color(DASH)))
        lines.append(Line())
        lines.append(Line(hang=1).add(" Do you want to make this edit to ").add(name, BOLD).add("?"))
        options = [
            "Yes",
            "Yes, and switch to accept edits for this session (shift+tab)",
            "No, and tell Claude what to do differently (esc)",
        ]
        for index, option in enumerate(options):
            picked = index == choice[0]
            line = Line(hang=6).add(" ❯ " if picked else "   ", color(LAVENDER))
            line.add("%d. " % (index + 1), color(GREY)).add(option, color(LAVENDER) if picked else "")
            lines.append(line)
        lines.append(Line())
        lines.append(Line(hang=1).add(" Esc to cancel · Tab to amend", color(GREY)))
        return lines
    return draw


def ask_block(header, question, options, choice):
    """The question of AskUserQuestion: its header, the question and the answers to pick from."""
    def draw(width):
        lines = [Line().add("─" * width, color(LAVENDER)), Line().add(" ☐ " + header + " ", color(LAVENDER))]
        lines.append(Line())
        lines.append(Line(hang=1).add(" " + question, BOLD))
        lines.append(Line())
        for index, (label, detail) in enumerate(list(options) + [("Type something.", "")]):
            picked = index == choice[0]
            line = Line(hang=6).add(" ❯ " if picked else "   ", color(LAVENDER))
            line.add("%d. " % (index + 1), color(GREY)).add(label, color(LAVENDER) if picked else "")
            lines.append(line)
            if detail:
                lines.append(Line(hang=6).add("      " + detail, color(GREY)))
        lines.append(Line())
        lines.append(Line(hang=1).add(" Enter to select · ↑/↓ to navigate · Esc to cancel", color(GREY)))
        return lines
    return draw


# ---------------------------------------------------------------------------------------------------------------
# Drakkar: hooks and the status line, sent in order on one thread.


class Drakkar:
    def __init__(self, session, settings, cwd):
        self.session = session
        self.cwd = cwd
        self.url = os.environ.get("DRAKKAR_HOOK_URL", "")
        self.settings = {}
        try:
            with open(settings) as file:
                self.settings = json.load(file)
        except (OSError, ValueError, TypeError):
            pass
        status = self.settings.get("statusLine") if isinstance(self.settings, dict) else None
        self.status_command = status.get("command") if isinstance(status, dict) else None
        self.queue = queue.Queue()
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        threading.Thread(target=self.run, daemon=True).start()

    def hook(self, event, **fields):
        body = {"hook_event_name": event, "session_id": self.session, "cwd": self.cwd, "permission_mode": "default"}
        body.update(fields)
        self.queue.put(("hook", body))

    def status(self, tokens):
        self.queue.put(("status", tokens))

    def post(self, url, body, timeout):
        request = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST")
        request.add_header("Content-Type", "application/json")
        request.add_header("X-Drakkar-Token", os.environ.get("DRAKKAR_TOKEN", ""))
        request.add_header("X-Drakkar-Agent", os.environ.get("DRAKKAR_AGENT_ID", ""))
        return self.opener.open(request, timeout=timeout).read()

    def call(self, tool, arguments):
        """Calls `tool` of Drakkar's MCP server as claude does; its answer's text."""
        body = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments}}
        url = self.url[:-len("/hook")] + "/mcp" if self.url.endswith("/hook") else self.url
        try:
            text = json.loads(self.post(url, body, 30))["result"]["content"][0]["text"]
        except Exception as error:
            text = "Error: %s" % error
        return text.strip() or "Done"

    def rewaking(self):
        """The `Stop` hook commands that wake the agent with what they print to stderr, as `asyncRewake` runs them."""
        commands = []
        for group in (self.settings.get("hooks") or {}).get("Stop") or []:
            for handler in group.get("hooks") or []:
                if handler.get("type") == "command" and handler.get("asyncRewake"):
                    commands.append(handler.get("command"))
        return [command for command in commands if command]

    def run(self):
        while True:
            kind, value = self.queue.get()
            try:
                if kind == "hook" and self.url:
                    self.post(self.url, value, 5)
                elif kind == "status" and self.status_command:
                    line = {
                        "session_id": self.session,
                        "cwd": self.cwd,
                        "model": {"id": MODEL_ID, "display_name": MODEL},
                        "effort": {"level": "medium"},
                        "context_window": {"context_window_size": 1000000, "current_usage": {"input_tokens": value}},
                    }
                    if LIMITS:
                        now = time.time()
                        line["rate_limits"] = {
                            name: {"used_percentage": used, "resets_at": int(now + hours * 3600)}
                            for name, (used, hours) in LIMITS.items()
                        }
                    subprocess.run(self.status_command, shell=True, input=json.dumps(line).encode(),
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
            except Exception:
                pass


# ---------------------------------------------------------------------------------------------------------------
# The transcript, where Claude Code keeps it: what Sessions in Drakkar reads.


def stamp():
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime()) + ".%03dZ" % int((time.time() % 1) * 1000)


class Transcript:
    def __init__(self, session, cwd, branch, entrypoint):
        config = os.environ.get("CLAUDE_CONFIG_DIR")
        folder = os.environ.get("CLAUDE_CODE_PROJECT_DIR_NAME") or re.sub("[^a-zA-Z0-9]", "-", cwd)
        self.path = os.path.join(config, "projects", folder, session + ".jsonl") if config else None
        self.session = session
        self.cwd = cwd
        self.branch = branch
        self.entrypoint = entrypoint
        self.parent = None
        self.lock = threading.Lock()

    def write(self, record):
        record.setdefault("uuid", str(uuid.uuid4()))
        if record["type"] in ("user", "assistant"):
            record.update(parentUuid=self.parent, isSidechain=False, userType="external", cwd=self.cwd,
                          sessionId=self.session, version=VERSION, gitBranch=self.branch, entrypoint=self.entrypoint,
                          timestamp=stamp())
            self.parent = record["uuid"]
        if not self.path:
            return
        with self.lock:
            try:
                os.makedirs(os.path.dirname(self.path), exist_ok=True)
                with open(self.path, "a") as file:
                    file.write(json.dumps(record, separators=(",", ":")) + "\n")
            except OSError:
                pass

    def prompt(self, text):
        self.write({"type": "user", "message": {"role": "user", "content": text}})

    def title(self, text):
        self.write({"type": "ai-title", "aiTitle": text, "sessionId": self.session})

    def say(self, text):
        self.write({"type": "assistant", "message": {"id": "msg_" + uuid.uuid4().hex[:24], "type": "message",
                    "role": "assistant", "model": MODEL_ID, "content": [{"type": "text", "text": text}]}})

    def tool(self, name, arguments, output, result):
        """A call and its result: `output` as the model read it, `result` as Claude Code keeps it for the user."""
        self.result(self.use(name, arguments), output, result)

    def use(self, name, arguments):
        """A call of tool `name`; its id, for its result."""
        tool = "toolu_" + uuid.uuid4().hex[:24]
        self.write({"type": "assistant", "message": {"id": "msg_" + uuid.uuid4().hex[:24], "type": "message",
                    "role": "assistant", "model": MODEL_ID,
                    "content": [{"type": "tool_use", "id": tool, "name": name, "input": arguments}]}})
        return tool

    def result(self, tool, output, result):
        self.write({"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": tool, "content": output}]}, "toolUseResult": result})


def hunks(before, after):
    """The `structuredPatch` of a change from `before` to `after`, as Claude Code keeps it."""
    old, new = before.splitlines(), after.splitlines()
    patch = []
    for group in difflib.SequenceMatcher(None, old, new).get_grouped_opcodes(3):
        lines = []
        for tag, i1, i2, j1, j2 in group:
            if tag == "equal":
                lines += [" " + line for line in old[i1:i2]]
            else:
                lines += ["-" + line for line in old[i1:i2]] + ["+" + line for line in new[j1:j2]]
        first, last = group[0], group[-1]
        patch.append({"oldStart": first[1] + 1, "oldLines": last[2] - first[1], "newStart": first[3] + 1,
                      "newLines": last[4] - first[3], "lines": lines})
    return patch


def rows_of(before, after, context=1):
    """The rows Claude Code shows of a change: the lines removed and added, with `context` lines around."""
    old, new = before.splitlines(), after.splitlines()
    rows = []
    for group in difflib.SequenceMatcher(None, old, new).get_grouped_opcodes(context):
        for tag, i1, i2, j1, j2 in group:
            if tag == "equal":
                rows += [(j1 + k + 1, " ", line) for k, line in enumerate(new[j1:j2])]
            else:
                rows += [(i1 + k + 1, "-", line) for k, line in enumerate(old[i1:i2])]
                rows += [(j1 + k + 1, "+", line) for k, line in enumerate(new[j1:j2])]
    return rows


# ---------------------------------------------------------------------------------------------------------------
# The session.


class Session:
    def __init__(self, screen, drakkar, transcript, key, cues):
        self.screen = screen
        self.drakkar = drakkar
        self.transcript = transcript
        self.key = key
        self.cues = cues
        self.keys = queue.Queue()
        self.prompts = queue.Queue()
        self.tokens = 42000
        self.started = time.time()
        self.reported = set()
        self.settled = False
        self.titled = False
        self.last = ""

    def wait(self, seconds, until=None):
        end = time.time() + seconds
        while time.time() < end:
            if until and until():
                return True
            self.screen.render()
            time.sleep(0.08)
        return False

    def queued(self):
        return not self.prompts.empty()

    def think(self, seconds, verb, until=None):
        state = {"since": self.started, "verb": verb, "tokens": 120, "offset": 0}
        self.screen.live = spinner_block(state)
        if until is None and seconds >= 600:
            until = self.queued
            if self.wait(seconds, until):
                raise Interrupted()
        else:
            self.wait(seconds, until)
        self.tokens += int(min(seconds, 60) * 40)

    def submit(self, prompt):
        """Shows `prompt` sent, as Claude Code does the moment Return is pressed."""
        with self.screen.lock:
            self.screen.blocks.append(prompt_block(prompt))
            self.screen.busy = True
            self.started = time.time()
        self.transcript.prompt(prompt)
        self.drakkar.hook("UserPromptSubmit", prompt=prompt)
        self.drakkar.status(self.tokens)

    def turn(self, prompt):
        turns = pick(self.key, TURNS)
        if isinstance(turns, dict):
            for words, steps in turns.items():
                if words in prompt:
                    return steps
            return turns.get("", [])
        return turns or [("think", 1.0, "Pondering"), ("say", "Done."), ("done", "Brewed for 1s")]

    def play(self, steps, prompt=""):
        try:
            for step in steps:
                self.step(step, prompt)
        except Interrupted:
            pass
        self.screen.busy = False
        self.screen.live = None

    def step(self, step, prompt):
        screen = self.screen
        kind = step[0]
        if kind == "think":
            self.think(step[1], step[2])
        elif kind == "title":
            if not self.titled:
                self.transcript.title(step[1])
                self.titled = True
        elif kind == "cue":
            path = os.path.join(self.cues, step[1])
            self.think(3600, step[2], until=lambda: os.path.exists(path))
        elif kind == "tool":
            _, name, argument, result, seconds = step
            state = {}
            screen.blocks.append(tool_block(name, argument, state))
            arguments = {"file_path": self.absolute(argument)}
            self.drakkar.hook("PreToolUse", tool_name=name, tool_input=arguments)
            self.wait(seconds)
            state.update(done=True, result=result)
            self.drakkar.hook("PostToolUse", tool_name=name, tool_input=arguments)
            if name == "Read":
                self.transcript_read(argument)
        elif kind == "edit":
            _, path, summary, rows, change = step
            tool = {"file_path": self.absolute(path)}
            self.drakkar.hook("PreToolUse", tool_name="Edit", tool_input=tool)
            self.change(change)
            screen.blocks.append(edit_block(path, summary, rows))
            self.drakkar.hook("PostToolUse", tool_name="Edit", tool_input=tool)
            self.wait(0.3)
        elif kind == "change":
            _, path, old, new = step
            self.edit(path, old, new, ask=False)
        elif kind == "ask_change":
            _, path, old, new = step
            self.edit(path, old, new, ask=True)
        elif kind == "write":
            _, path, content = step
            self.write(path, content)
        elif kind == "mcp":
            self.mcp(step)
        elif kind == "ask":
            self.ask(step)
        elif kind == "question":
            self.question(step[1], step[2], step[3])
        elif kind == "bash":
            self.bash(step[1], step[2], step[3] if len(step) > 3 else None)
        elif kind == "run":
            self.run(step[1], step[2] if len(step) > 2 else None)
        elif kind == "say":
            self.say(step[1])
        elif kind == "table":
            _, header, rows = step
            screen.live = None
            screen.blocks.append(table_block(header, rows))
            markdown = ["| " + " | ".join(header) + " |", "|" + "|".join("---" for _ in header) + "|"]
            markdown += ["| " + " | ".join(row) + " |" for row in rows]
            self.last = "\n".join(markdown)
            self.transcript.say(self.last)
            self.wait(0.3)
        elif kind == "reported":
            self.reports(step[1], step[2], step[3], prompt)
        elif kind == "done":
            self.done(step[1])

    def say(self, text):
        self.screen.live = None
        self.screen.blocks.append(say_block(text))
        self.last = text
        self.transcript.say(text)
        self.wait(0.3)

    def done(self, words):
        screen = self.screen
        screen.live = None
        screen.busy = False
        screen.blocks.append(done_block(words))
        self.drakkar.hook("Stop", stop_hook_active=False, last_assistant_message=self.last)
        self.drakkar.status(self.tokens)
        screen.render()
        for command in [] if self.settled else self.drakkar.rewaking():
            threading.Thread(target=self.rewake, args=(command,), daemon=True).start()

    def rewake(self, command):
        """Runs a `Stop` hook in the background, as `asyncRewake` does: its exit status 2 wakes the agent."""
        body = {"hook_event_name": "Stop", "session_id": self.drakkar.session, "cwd": self.drakkar.cwd,
                "stop_hook_active": False, "last_assistant_message": self.last}
        try:
            ran = subprocess.run(["/bin/sh", "-c", command], input=json.dumps(body).encode(),
                                 stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=3600)
        except Exception:
            return
        if ran.returncode == 2 and ran.stderr.strip():
            self.prompts.put(("wake", ran.stderr.decode("utf-8", "replace").strip()))

    def reports(self, names, waiting, last, text):
        """The answer to the reports of the workspaces the agent made: `waiting` until all `names` reported."""
        self.reported.update(re.findall(r"Workspace (\S+) finished", text))
        left = [name for name in names if name not in self.reported]
        if left:
            self.say(waiting % ", ".join(left))
            self.done("Brewed for 2s")
        else:
            self.settled = True
            for step in last:
                self.step(step, text)

    def mcp(self, step):
        _, tool, arguments, shown = step[:4]
        name = "mcp__drakkar__" + tool
        state = {}
        self.screen.blocks.append(tool_block("drakkar - %s (MCP)" % tool, shown, state))
        self.drakkar.hook("PreToolUse", tool_name=name, tool_input=arguments)
        self.wait(0.4)
        answer = self.drakkar.call(tool, arguments)
        state.update(done=True, result=step[4] if len(step) > 4 else answer.splitlines()[0])
        self.transcript.tool(name, arguments, answer, [{"type": "text", "text": answer}])
        self.drakkar.hook("PostToolUse", tool_name=name, tool_input=arguments)
        self.wait(0.4)

    def ask(self, step):
        _, path, rows, change = step
        self.permission(path, rows)
        self.change(change)
        self.screen.blocks.append(edit_block(path, "Updated %s with %s" % (path, self.counts(rows)), rows))
        self.drakkar.hook("PostToolUse", tool_name="Edit", tool_input={"file_path": self.absolute(path)})
        self.wait(0.2)

    def permission(self, path, rows):
        """Asks the user whether to make the edit of `rows` to `path`, as Claude Code does, and waits for the answer."""
        screen = self.screen
        tool = {"file_path": self.absolute(path)}
        self.drakkar.hook("PreToolUse", tool_name="Edit", tool_input=tool)
        screen.live = None
        choice = [0]
        screen.dialog = question_block(path, rows, choice)
        self.drakkar.hook("PermissionRequest", tool_name="Edit", tool_input=tool)
        while True:
            screen.render()
            try:
                key = self.keys.get(timeout=0.1)
            except queue.Empty:
                continue
            if key == "down":
                choice[0] = min(choice[0] + 1, 2)
            elif key == "up":
                choice[0] = max(choice[0] - 1, 0)
            elif key in ("1", "2"):
                choice[0] = int(key) - 1
                break
            elif key == "enter":
                break
        if choice[0] == 1:
            screen.mode = "accept"
        screen.dialog = None

    def edit(self, path, old, new, ask):
        before = self.read(path)
        after = before.replace(old, new, 1) if old in before else before
        rows = rows_of(before, after)
        if ask:
            self.permission(path, rows)
        else:
            self.drakkar.hook("PreToolUse", tool_name="Edit", tool_input={"file_path": self.absolute(path)})
        self.save(path, after)
        summary = "Updated %s with %s" % (path, self.counts(rows))
        self.screen.blocks.append(edit_block(path, summary, rows))
        arguments = {"file_path": self.absolute(path), "old_string": old, "new_string": new, "replace_all": False}
        result = {"filePath": self.absolute(path), "oldString": old, "newString": new, "originalFile": before,
                  "structuredPatch": hunks(before, after), "userModified": False, "replaceAll": False}
        self.transcript.tool("Edit", arguments, "The file %s has been updated." % self.absolute(path), result)
        self.drakkar.hook("PostToolUse", tool_name="Edit", tool_input=arguments)
        self.wait(0.3)

    def write(self, path, content):
        tool = {"file_path": self.absolute(path), "content": content}
        self.drakkar.hook("PreToolUse", tool_name="Write", tool_input=tool)
        lines = content.count("\n")
        state = {"done": True, "result": "Wrote %d lines to %s" % (lines, path)}
        self.save(path, content)
        self.screen.blocks.append(tool_block("Write", path, state))
        result = {"type": "create", "filePath": self.absolute(path), "content": content, "structuredPatch": []}
        self.transcript.tool("Write", tool, "File created successfully at: %s" % self.absolute(path), result)
        self.drakkar.hook("PostToolUse", tool_name="Write", tool_input=tool)
        self.wait(0.3)

    def transcript_read(self, path):
        content = self.read(path)
        lines = content.count("\n")
        result = {"type": "text", "file": {"filePath": self.absolute(path), "content": content, "numLines": lines,
                                           "startLine": 1, "totalLines": lines}}
        self.transcript.tool("Read", {"file_path": self.absolute(path)}, content, result)

    def question(self, header, question, options):
        """Asks the user `question` with AskUserQuestion and waits for the answer, as Claude Code does."""
        screen = self.screen
        arguments = {"questions": [{"question": question, "header": header, "multiSelect": False,
                                    "options": [{"label": label, "description": detail}
                                                for label, detail in options]}]}
        self.drakkar.hook("PreToolUse", tool_name="AskUserQuestion", tool_input=arguments)
        screen.live = None
        choice = [0]
        screen.dialog = ask_block(header, question, options, choice)
        while True:
            screen.render()
            try:
                key = self.keys.get(timeout=0.1)
            except queue.Empty:
                continue
            if key == "down":
                choice[0] = min(choice[0] + 1, len(options))
            elif key == "up":
                choice[0] = max(choice[0] - 1, 0)
            elif key == "enter":
                break
        screen.dialog = None
        answer = options[min(choice[0], len(options) - 1)][0]
        screen.blocks.append(feedback_block("· %s → %s" % (question, answer)))
        self.transcript.tool("AskUserQuestion", arguments, "User answered: %s" % answer,
                             {"questions": arguments["questions"], "answers": {question: answer}})
        self.drakkar.hook("PostToolUse", tool_name="AskUserQuestion", tool_input=arguments)

    def bash(self, command, seconds, result):
        """A command that runs `seconds`, or until a prompt comes, and then shows `result`."""
        state = {"running": "Running… (0s · timeout 10m)"}
        self.screen.blocks.append(tool_block("Bash", command, state))
        self.drakkar.hook("PreToolUse", tool_name="Bash", tool_input={"command": command})
        call = self.transcript.use("Bash", {"command": command})
        spin = {"since": self.started, "verb": "Percolating", "tokens": 1900, "offset": 31}
        self.screen.live = spin_block = spinner_block(spin)
        started = time.time() - 23
        end = time.time() + seconds
        while time.time() < end and not (result and self.queued()):
            elapsed = int(time.time() - started)
            shown = "%ds · timeout 10m" % elapsed if elapsed < 600 else "%dm %ds" % (elapsed // 60, elapsed % 60)
            state["running"] = "Running… (%s)" % shown
            self.wait(0.25)
        if result is None:
            return
        state.pop("running", None)
        state.update(done=True, result=result)
        self.screen.live = None if self.screen.live is spin_block else self.screen.live
        self.transcript.result(call, result, {"stdout": result, "stderr": "", "interrupted": False, "isImage": False})
        self.drakkar.hook("PostToolUse", tool_name="Bash", tool_input={"command": command})
        if self.queued():
            raise Interrupted()

    def run(self, command, shown):
        """Runs `command` in the session's folder, as the Bash tool does, and shows the first `shown` lines of its
        output, the last for a negative `shown`."""
        state = {"running": "Running…"}
        self.screen.blocks.append(tool_block("Bash", command, state))
        self.drakkar.hook("PreToolUse", tool_name="Bash", tool_input={"command": command})
        ran = subprocess.run(["/bin/sh", "-c", command], cwd=self.drakkar.cwd, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
        output = ran.stdout.decode("utf-8", "replace").strip()
        lines = output.splitlines()
        lines = (lines[shown:] if shown < 0 else lines[:shown]) if shown else lines
        state.pop("running", None)
        state.update(done=True, result="\n".join(lines) or "(No output)")
        self.transcript.tool("Bash", {"command": command}, output,
                             {"stdout": output, "stderr": "", "interrupted": False, "isImage": False})
        self.drakkar.hook("PostToolUse", tool_name="Bash", tool_input={"command": command})
        self.wait(0.4)

    @staticmethod
    def counts(rows):
        added = sum(1 for row in rows if row[1] == "+")
        removed = sum(1 for row in rows if row[1] == "-")
        words = "%d addition%s" % (added, "" if added == 1 else "s")
        if removed:
            words += " and %d removal%s" % (removed, "" if removed == 1 else "s")
        return words

    def absolute(self, path):
        return os.path.join(self.drakkar.cwd, path)

    def read(self, path):
        try:
            with open(self.absolute(path)) as file:
                return file.read()
        except OSError:
            return ""

    def save(self, path, text):
        try:
            os.makedirs(os.path.dirname(self.absolute(path)), exist_ok=True)
            with open(self.absolute(path), "w") as file:
                file.write(text)
        except OSError:
            pass

    def change(self, change):
        if not change:
            return
        path, old, new = change
        text = self.read(path)
        if old in text:
            self.save(path, text.replace(old, new, 1))

    def work(self):
        """Plays each prompt as it comes: one sent, one typed while the turn before ran, or the reports of a wake."""
        while True:
            kind, text = self.prompts.get()
            time.sleep(0.25)
            if kind == "wake":
                self.screen.blocks.append(feedback_block(self.heading(text)))
                self.screen.busy = True
                self.started = time.time()
            elif kind == "queued":
                self.submit(text)
            self.play(self.turn(text), text)
            self.screen.render()

    @staticmethod
    def heading(reports):
        """What Claude Code shows of the reports it was woken with: the line of each workspace."""
        lines = [line.rstrip(":") for line in reports.splitlines() if line.startswith("Workspace ")]
        return "\n".join(lines) or reports.splitlines()[0]


def git(*arguments):
    found = subprocess.run(["git"] + list(arguments), capture_output=True, text=True)
    return found.stdout.strip() if found.returncode == 0 else ""


def place():
    top = git("rev-parse", "--show-toplevel")
    if not top:
        return os.path.basename(os.getcwd()), ""
    # A workspace lives in <worktrees>/<project>-<hash>/<name>: its project is the main checkout's folder.
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    project = os.path.basename(os.path.dirname(common)) if common.endswith("/.git") else os.path.basename(top)
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    return project + ":" + branch, branch


def pick(key, table):
    for candidate in (key, key.split(":")[0] + ":*", key.split(":")[0]):
        if candidate in table:
            return table[candidate]
    return None


def option(arguments, name):
    for index, argument in enumerate(arguments):
        if argument == name and index + 1 < len(arguments):
            return arguments[index + 1]
    return None


def headless(arguments):
    """`claude -p`: the answer HEADLESS gives the prompt on stdin, in stream-json, as Claude Code prints it."""
    prompt = sys.stdin.read()
    session = option(arguments, "--resume") or option(arguments, "--session-id") or str(uuid.uuid4())
    answer = next((text for words, text in HEADLESS.items() if words in prompt), "Done.")
    key, branch = place()
    transcript = Transcript(session, os.getcwd(), branch, "sdk-cli")
    transcript.prompt(prompt)
    transcript.say(answer)
    if "--include-partial-messages" in arguments:
        stream(answer, session)
        return
    lines = [
        {"type": "system", "subtype": "init", "session_id": session, "model": MODEL_ID, "cwd": os.getcwd()},
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": answer}]},
         "session_id": session},
        {"type": "result", "subtype": "success", "is_error": False, "result": answer, "session_id": session,
         "duration_ms": 13400, "num_turns": 4, "usage": {"input_tokens": 38200, "output_tokens": 2400},
         "permission_denials": []},
    ]
    for index, line in enumerate(lines):
        if index:
            time.sleep(6)
        sys.stdout.write(json.dumps(line) + "\n")
        sys.stdout.flush()


def stream(answer, session):
    """The answer of a run with --include-partial-messages: a Read of each file it names with a line, then its text in
    pieces as stream_event deltas, then the whole message and the result."""
    def send(line, pause=0.0):
        time.sleep(pause)
        sys.stdout.write(json.dumps(line) + "\n")
        sys.stdout.flush()

    root = os.path.realpath(os.getcwd())
    send({"type": "system", "subtype": "init", "session_id": session, "model": MODEL_ID, "cwd": os.getcwd()})
    paths = list(dict.fromkeys(re.findall(r"`([\w./-]+\.\w+):\d+", answer)))
    for index, path in enumerate(paths):
        use = {"type": "tool_use", "id": "toolu_read_%d" % index, "name": "Read",
               "input": {"file_path": os.path.join(root, path)}}
        send({"type": "assistant", "message": {"role": "assistant", "content": [use]}, "session_id": session},
             0.2)
    pieces = re.findall(r"\S+\s*", answer)
    time.sleep(0.3)
    for start in range(0, len(pieces), 3):
        delta = {"type": "text_delta", "text": "".join(pieces[start:start + 3])}
        send({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": delta},
              "session_id": session}, 0.06)
    send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": answer}]},
          "session_id": session}, 0.1)
    send({"type": "result", "subtype": "success", "is_error": False, "result": answer, "session_id": session,
          "duration_ms": 3100, "num_turns": 3, "usage": {"input_tokens": 21400, "output_tokens": 160},
          "permission_denials": []})


def main():
    arguments = sys.argv[1:]
    if "--version" in arguments:
        print("%s (Claude Code)" % VERSION)
        return
    if arguments[:2] == ["auth", "status"]:
        print(json.dumps({"loggedIn": True, "authMethod": "claude.ai"}))
        return
    if "--input-format" in arguments:
        models = [("opus", "Opus 5.6"), ("fable", "Fable 5.2"), ("sonnet", "Sonnet 5.6"), ("haiku", "Haiku 5.5")]
        told = [{"value": value, "displayName": name, "resolvedModel": value} for value, name in models]
        for request, response in (("models", {"models": told}), ("settings", {"applied": {"model": "opus"}})):
            answer = {"subtype": "success", "request_id": request, "response": response}
            print(json.dumps({"type": "control_response", "response": answer}))
        return
    if any(argument in ("-p", "--print") for argument in arguments) or arguments[:1] == ["auth"]:
        fallback = os.environ.get("REPLAY_CLAUDE_FALLBACK", "")
        if HEADLESS or not fallback:
            headless(arguments)
            return
        os.execv(fallback, [fallback] + arguments)
    session, prompt, resumed = str(uuid.uuid4()), None, False
    for index, argument in enumerate(arguments):
        following = arguments[index + 1] if index + 1 < len(arguments) else None
        if argument == "--session-id" and following:
            session = following
        elif argument == "--resume" and following:
            session, resumed = following, True
        elif argument == "--":
            prompt = " ".join(arguments[index + 1:])
            break
    key, branch = place()
    home = os.environ.get("REPLAY_CLAUDE_HOME", "")
    folder = os.getcwd()
    shown = "~" + folder[len(home):] if home and folder.startswith(home + "/") else folder
    screen = Screen(shown)
    screen.mode = pick(key, MODES) or "accept"
    drakkar = Drakkar(session, option(arguments, "--settings"), folder)
    transcript = Transcript(session, folder, branch, "cli")
    claude = Session(screen, drakkar, transcript, key, os.environ.get("REPLAY_CLAUDE_CUES", "/nonexistent"))

    stdin = sys.stdin.fileno()
    saved = termios.tcgetattr(stdin) if os.isatty(stdin) else None
    if saved:
        tty.setraw(stdin)
    signal.signal(signal.SIGWINCH, lambda *_: screen.render())
    # Bracketed paste on, as Claude Code asks: a pasted text with lines in it is one prompt.
    os.write(sys.stdout.fileno(), b"\x1b]0;\xe2\x9c\xb3 Claude Code\x07\x1b[?2004h\x1b[2J\x1b[3J\x1b[H")
    drakkar.hook("SessionStart", source="resume" if resumed else "startup")
    drakkar.status(0)
    screen.render()

    if prompt and not resumed:
        claude.submit(prompt)
        claude.prompts.put(("sent", prompt))
    threading.Thread(target=claude.work, daemon=True).start()
    pending = b""
    pasting = False
    try:
        while True:
            ready, _, _ = select.select([stdin], [], [], 0.1)
            if not ready:
                continue
            data = os.read(stdin, 1024)
            if not data:
                break
            pending += data
            while pending:
                if pending.startswith(b"\x1b[A") or pending.startswith(b"\x1bOA"):
                    claude.keys.put("up")
                    pending = pending[3:]
                elif pending.startswith(b"\x1b[B") or pending.startswith(b"\x1bOB"):
                    claude.keys.put("down")
                    pending = pending[3:]
                elif pending.startswith(b"\x1b[200~") or pending.startswith(b"\x1b[201~"):
                    pasting = pending.startswith(b"\x1b[200~")
                    pending = pending[6:]
                elif pasting and pending[:1] in (b"\r", b"\n"):
                    pending = pending[2:] if pending.startswith(b"\r\n") else pending[1:]
                    screen.input += "\n"
                elif pending.startswith(b"\x1b"):
                    pending = pending[3:] if len(pending) >= 3 and pending[1:2] in (b"[", b"O") else pending[1:]
                elif pending[:1] in (b"\r", b"\n"):
                    pending = pending[1:]
                    if screen.dialog:
                        claude.keys.put("enter")
                    elif screen.input.strip() == "/exit":
                        drakkar.hook("SessionEnd", reason="prompt_input_exit")
                        time.sleep(0.3)
                        return
                    elif screen.input.strip():
                        text, screen.input = screen.input.strip("\n"), ""
                        if screen.busy:
                            claude.prompts.put(("queued", text))
                        else:
                            claude.submit(text)
                            claude.prompts.put(("sent", text))
                    screen.render()
                elif pending[:1] in (b"\x7f", b"\x08"):
                    pending = pending[1:]
                    screen.input = screen.input[:-1]
                    screen.render()
                elif pending[:1] == b"\x03":
                    pending = pending[1:]
                else:
                    end = len(pending)
                    for special in (b"\r", b"\n", b"\x1b", b"\x7f", b"\x08", b"\x03"):
                        found = pending.find(special)
                        if found > 0:
                            end = min(end, found)
                    text = pending[:end].decode("utf-8", "ignore")
                    pending = pending[end:]
                    if screen.dialog:
                        for letter in text:
                            claude.keys.put(letter)
                    else:
                        screen.input += "".join(letter for letter in text if letter.isprintable())
                        screen.render()
    finally:
        if saved:
            termios.tcsetattr(stdin, termios.TCSADRAIN, saved)


if __name__ == "__main__":
    main()
