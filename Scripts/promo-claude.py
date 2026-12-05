#!/usr/bin/python3 -I
"""Claude Code, replayed, for the promo film (PromoScenario, Scripts/promo.sh).

Draws what Claude Code draws in its terminal (the welcome lines, the prompt, the spinner, tool calls, edits with
their diff, the edit question, the answer) and sends Drakkar the hooks a real session sends at the same moments
(SessionStart, UserPromptSubmit, PreToolUse, PermissionRequest, PostToolUse, Stop) and its status line, so every
take of the film is the same and short. No network, no model.

What a session does is TURNS, picked by where it runs: `<repository folder>:<branch>`, then `<repository folder>:*`,
then `<folder>`. A prompt given after `--` plays at once; a prompt typed and sent with Return plays the folder's turn
for typed prompts. A step `cue` waits for the file of its name in PROMO_CLAUDE_CUES: the film says when it goes on.
An edit step can also make its change in the file, so Drakkar sees the workspace change.

`--version`, `auth` and `-p` go to the scenarios' stand-in, PROMO_CLAUDE_FALLBACK.
"""
import json
import os
import queue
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
MODEL = "Opus 5.5"
PLAN = "Claude Max"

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

# ---------------------------------------------------------------------------------------------------------------
# What each session does.

VALIDATE_OLD = '        bookmark = Bookmark(url=url, title=title)\n'
VALIDATE_NEW = (
    '        if not url.startswith(("http://", "https://")):\n'
    '            raise ValueError(f"not a web address: {url}")\n'
    '        bookmark = Bookmark(url=url, title=title)\n'
)
SEARCH_BOX_OLD = '  <ul id="list"></ul>\n'
SEARCH_BOX_NEW = (
    '  <input type="search">\n'
    '  <ul id="list"></ul>\n'
)
RATE_LIMIT = (
    "Limit each client to 60 requests a minute on every route; past that, answer 429 with Retry-After.\n"
    "\n"
    "1. Count requests per client IP\n"
    "2. Make the limit a setting\n"
    "3. Add a test\n"
)
PAGES_OLD = (
    '        if self.path == "/bookmarks":\n'
    '            self.reply(200, [b.to_dict() for b in store.all()])\n'
)
PAGES_NEW = (
    '        url = urlparse(self.path)\n'
    '        if url.path == "/bookmarks":\n'
    '            limit, offset = page(parse_qs(url.query))\n'
    '            items = store.all()[offset:offset + limit]\n'
    '            self.reply(200, [b.to_dict() for b in items])\n'
)
PAGES_TEST = """import unittest

from bookmarks.app import page


class PageTest(unittest.TestCase):
    def test_defaults(self) -> None:
        self.assertEqual(page({}), (50, 0))

    def test_limit_and_offset(self) -> None:
        self.assertEqual(page({"limit": ["10"], "offset": ["20"]}), (10, 20))

    def test_limit_is_capped(self) -> None:
        self.assertEqual(page({"limit": ["5000"]}), (200, 0))


if __name__ == "__main__":
    unittest.main()
"""
VERSION_OLD = 'ROUTES = {"/health": health}\n'
VERSION_NEW = (
    'def version() -> dict:\n'
    '    return {"version": "1.2.0"}\n'
    '\n'
    '\n'
    'ROUTES = {"/health": health, "/version": version}\n'
)

TURNS = {
    "bookmarks:feature/health-endpoint": [
        ("think", 0.6, "Pondering"),
        ("tool", "Read", "bookmarks/app.py", "Read 52 lines", 0.4),
        ("edit", "bookmarks/app.py", "Updated bookmarks/app.py with 9 additions and 1 removal", [
            (12, " ", "    def do_GET(self) -> None:"),
            (13, "+", '        if self.path == "/health":'),
            (14, "+", '            self.reply(200, {"status": "ok", ...})'),
            (15, "+", '        elif self.path == "/bookmarks":'),
        ], None),
        ("tool", "Write", "tests/test_app.py", "Wrote 27 lines to tests/test_app.py", 0.4),
        ("cue", "health-done", "Pondering"),
        ("say", "Added GET /health: it answers the status, the uptime in seconds and the number of bookmarks, "
                "with a test in tests/test_app.py."),
        ("done", "Brewed for 48s"),
    ],
    "bookmarks:fix/validate-urls": [
        ("think", 0.6, "Noodling"),
        ("tool", "Read", "bookmarks/store.py", "Read 36 lines", 0.4),
        ("cue", "validate-done", "Noodling"),
        ("edit", "bookmarks/store.py", "Updated bookmarks/store.py with 2 additions", [
            (21, " ", "    def add(self, url: str, title: str = \"\") -> Bookmark:"),
            (22, "+", "        if not url.startswith((\"http://\", \"https://\")):"),
            (23, "+", "            raise ValueError(f\"not a web address: {url}\")"),
            (24, " ", "        bookmark = Bookmark(url=url, title=title)"),
        ], ("bookmarks/store.py", VALIDATE_OLD, VALIDATE_NEW)),
        ("say", "Store.add now refuses anything but http:// and https://."),
        ("done", "Brewed for 21s"),
    ],
    "bookmarks:feature/pagination": [
        ("think", 0.5, "Percolating"),
        ("tool", "Read", "bookmarks/app.py", "Read 52 lines", 0.3),
        ("edit", "bookmarks/app.py", "Updated bookmarks/app.py with 5 additions and 2 removals", [
            (11, " ", "    def do_GET(self) -> None:"),
            (12, "-", '        if self.path == "/bookmarks":'),
            (12, "+", "        url = urlparse(self.path)"),
            (13, "+", '        if url.path == "/bookmarks":'),
            (14, "+", "            limit, offset = page(parse_qs(url.query))"),
            (15, "+", "            items = store.all()[offset:offset + limit]"),
            (13, "-", "            self.reply(200, [b.to_dict() for b in store.all()])"),
            (16, "+", "            self.reply(200, [b.to_dict() for b in items])"),
        ], ("bookmarks/app.py", PAGES_OLD, PAGES_NEW)),
        ("write", "tests/test_pagination.py", PAGES_TEST),
        ("bash", "python3 -m unittest -v", 3600),
    ],
    "bookmarks:*": [
        ("think", 0.7, "Pondering"),
        ("tool", "Read", "web/index.html", "Read 46 lines", 0.5),
        ("think", 0.5, "Pondering"),
        ("edit", "web/index.html", "Updated web/index.html with 1 addition", [
            (8, " ", "  <h1>Bookmarks</h1>"),
            (9, "+", '  <input type="search">'),
            (10, " ", '  <ul id="list"></ul>'),
        ], ("web/index.html", SEARCH_BOX_OLD, SEARCH_BOX_NEW)),
        ("think", 3600, "Pondering"),
    ],
    "api:main": [
        ("think", 0.8, "Simmering"),
        ("tool", "Read", "api/app.py", "Read 34 lines", 0.5),
        ("cue", "api-ask", "Simmering"),
        ("think", 0.5, "Simmering"),
        ("ask", "api/app.py", [
            (9, "+", "def version() -> dict:"),
            (10, "+", '    return {"version": "1.2.0"}'),
            (11, "+", ""),
            (12, "+", ""),
            (13, "-", 'ROUTES = {"/health": health}'),
            (13, "+", 'ROUTES = {"/health": health, "/version": version}'),
        ], ("api/app.py", VERSION_OLD, VERSION_NEW)),
        ("think", 0.7, "Simmering"),
        ("say", 'Added GET /version: it answers {"version": "1.2.0"}.'),
        ("done", "Brewed for 14s"),
    ],
    "scratch": [
        ("think", 1.1, "Pondering"),
        ("mcp", "backlog_add",
         {"backlog_of": "api", "title": "Rate-limit the API", "label": "feature", "body": RATE_LIMIT},
         'backlog_of: "api", title: "Rate-limit the API"'),
        ("say", "Added #4 \u201cRate-limit the API\u201d to api's backlog: 60 requests a minute per client, "
                "429 with Retry-After, and a 3-step plan."),
        ("done", "Brewed for 4s"),
    ],
}

# How each folder's claude may edit: the line under the prompt.
MODES = {"api": "manual", "scratch": "manual"}


# ---------------------------------------------------------------------------------------------------------------
# Drawing.


def color(rgb, background=False):
    return "\x1b[%d;2;%d;%d;%dm" % (48 if background else 38, rgb[0], rgb[1], rgb[2])


RESET = "\x1b[0m"
BOLD = "\x1b[1m"


class Line:
    """One line of the screen: its text with styles, and how many columns it takes."""

    def __init__(self):
        self.parts = []
        self.width = 0

    def add(self, text, style=""):
        self.parts.append((style, text))
        self.width += len(text)
        return self

    def fill(self, columns, style=""):
        if self.width < columns:
            self.add(" " * (columns - self.width), style)
        return self

    def text(self, columns):
        """The line drawn in `columns`, cut with … where it is longer: a narrow pane never wraps it."""
        out, left = [], columns
        for style, text in self.parts:
            if left <= 0:
                break
            if len(text) > left:
                text = text[:max(left - 1, 0)] + "…"
            out.append(style + text + (RESET if style else ""))
            left -= len(text)
        return "".join(out)


def wrap(text, width):
    words = text.split(" ")
    lines = [""]
    for word in words:
        if lines[-1] and len(lines[-1]) + 1 + len(word) > width:
            lines.append(word)
        else:
            lines[-1] = (lines[-1] + " " + word) if lines[-1] else word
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
        line = Line().add("  ")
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
                cursor = len(lines)
                lines.append(Line().add("❯ ", color(GREY) if self.busy else "").add(self.input))
                lines.append(Line().add("─" * width, color(RULE)))
                lines.append(self.footer(width))
            if len(lines) > rows:
                cut = len(lines) - rows
                lines = lines[cut:]
                if cursor is not None:
                    cursor -= cut
            out = ["\x1b[?2026h\x1b[?25l\x1b[H"]
            for index, line in enumerate(lines):
                out.append(line.text(width) + RESET + "\x1b[K")
                if index < len(lines) - 1:
                    out.append("\r\n")
            out.append("\x1b[J")
            if cursor is not None and cursor >= 0:
                out.append("\x1b[%d;%dH\x1b[?25h" % (cursor + 1, 3 + len(self.input)))
            out.append("\x1b[?2026l")
            os.write(sys.stdout.fileno(), "".join(out).encode())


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
        lines = [Line().add("⏺ ", dot).add(name, BOLD).add("(" + argument + ")")]
        if state.get("running"):
            lines.append(Line().add("  ⎿  ", color(GREY)).add(state["running"], color(GREY)))
            lines.append(Line().add("     (ctrl+b to run in background)", color(GREY)))
        elif state.get("result"):
            lines.append(Line().add("  ⎿  ", color(GREY)).add(state["result"]))
        return lines
    return draw


def diff_lines(rows, width, indent):
    lines = []
    for number, sign, code in rows:
        line = Line().add(" " * indent)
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
        lines = [Line().add("⏺ ", color(GREEN)).add("Update", BOLD).add("(" + path + ")")]
        lines.append(Line().add("  ⎿  ", color(GREY)).add(summary))
        return lines + diff_lines(rows, width, 6)
    return draw


def say_block(text):
    def draw(width):
        lines = []
        for index, part in enumerate(wrap(text, width - 2)):
            lines.append(Line().add("⏺ " if index == 0 else "  ", color(WHITE)).add(part))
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
        line = Line().add(frame + " ", color(ORANGE))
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
        lines.append(Line().add(" " + path, color(GREY)))
        lines.append(Line().add("╌" * width, color(DASH)))
        lines += diff_lines(rows, width, 1)
        lines.append(Line().add("╌" * width, color(DASH)))
        lines.append(Line())
        lines.append(Line().add(" Do you want to make this edit to ").add(name, BOLD).add("?"))
        options = [
            "Yes",
            "Yes, and switch to accept edits for this session (shift+tab)",
            "No, and tell Claude what to do differently (esc)",
        ]
        for index, option in enumerate(options):
            picked = index == choice[0]
            line = Line().add(" ❯ " if picked else "   ", color(LAVENDER))
            line.add("%d. " % (index + 1), color(GREY)).add(option, color(LAVENDER) if picked else "")
            lines.append(line)
        lines.append(Line())
        lines.append(Line().add(" Esc to cancel · Tab to amend", color(GREY)))
        return lines
    return draw


# ---------------------------------------------------------------------------------------------------------------
# Drakkar: hooks and the status line, sent in order on one thread.


class Drakkar:
    def __init__(self, session, settings, cwd):
        self.session = session
        self.cwd = cwd
        self.url = os.environ.get("DRAKKAR_HOOK_URL", "")
        self.status_command = None
        try:
            with open(settings) as file:
                self.status_command = json.load(file).get("statusLine", {}).get("command")
        except (OSError, ValueError, TypeError, AttributeError):
            pass
        self.queue = queue.Queue()
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        threading.Thread(target=self.run, daemon=True).start()

    def hook(self, event, **fields):
        body = {"hook_event_name": event, "session_id": self.session, "cwd": self.cwd, "permission_mode": "default"}
        body.update(fields)
        self.queue.put(("hook", body))

    def status(self, tokens):
        self.queue.put(("status", tokens))

    def call(self, tool, arguments):
        """Calls `tool` of Drakkar's MCP server as claude does; the first line of its answer."""
        body = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments}}
        url = self.url[:-len("/hook")] + "/mcp" if self.url.endswith("/hook") else self.url
        try:
            request = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST")
            request.add_header("Content-Type", "application/json")
            request.add_header("X-Drakkar-Token", os.environ.get("DRAKKAR_TOKEN", ""))
            request.add_header("X-Drakkar-Agent", os.environ.get("DRAKKAR_AGENT_ID", ""))
            answer = json.loads(self.opener.open(request, timeout=10).read())
            text = answer["result"]["content"][0]["text"]
        except Exception as error:
            text = "Error: %s" % error
        return text.strip().splitlines()[0] if text.strip() else "Done"

    def run(self):
        while True:
            kind, value = self.queue.get()
            try:
                if kind == "hook" and self.url:
                    request = urllib.request.Request(self.url, data=json.dumps(value).encode(), method="POST")
                    request.add_header("Content-Type", "application/json")
                    request.add_header("X-Drakkar-Token", os.environ.get("DRAKKAR_TOKEN", ""))
                    request.add_header("X-Drakkar-Agent", os.environ.get("DRAKKAR_AGENT_ID", ""))
                    self.opener.open(request, timeout=5).read()
                elif kind == "status" and self.status_command:
                    line = {
                        "session_id": self.session,
                        "cwd": self.cwd,
                        "model": {"id": "claude-opus-5-5", "display_name": MODEL},
                        "effort": {"level": "medium"},
                        "context_window": {"context_window_size": 1000000, "current_usage": {"input_tokens": value}},
                    }
                    subprocess.run(self.status_command, shell=True, input=json.dumps(line).encode(),
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
            except Exception:
                pass


# ---------------------------------------------------------------------------------------------------------------
# The session.


class Session:
    def __init__(self, screen, drakkar, turn, cues):
        self.screen = screen
        self.drakkar = drakkar
        self.turn = turn
        self.cues = cues
        self.keys = queue.Queue()
        self.tokens = 42000
        self.started = time.time()

    def wait(self, seconds, until=None):
        end = time.time() + seconds
        while time.time() < end:
            if until and until():
                return
            self.screen.render()
            time.sleep(0.08)

    def think(self, seconds, verb, until=None):
        state = {"since": self.started, "verb": verb, "tokens": 120, "offset": 0}
        self.screen.live = spinner_block(state)
        self.wait(seconds, until)
        self.tokens += int(seconds * 40)

    def submit(self, prompt):
        """Shows `prompt` sent, as Claude Code does the moment Return is pressed."""
        with self.screen.lock:
            self.screen.blocks.append(prompt_block(prompt))
            self.screen.busy = True
            self.started = time.time()
        self.drakkar.hook("UserPromptSubmit", prompt=prompt)
        self.drakkar.status(self.tokens)

    def play(self):
        screen = self.screen
        last = ""
        for step in self.turn:
            kind = step[0]
            if kind == "think":
                self.think(step[1], step[2])
            elif kind == "cue":
                path = os.path.join(self.cues, step[1])
                self.think(3600, step[2], until=lambda: os.path.exists(path))
            elif kind == "tool":
                _, name, argument, result, seconds = step
                state = {}
                screen.blocks.append(tool_block(name, argument, state))
                self.drakkar.hook("PreToolUse", tool_name=name, tool_input={"file_path": self.absolute(argument)})
                self.wait(seconds)
                state.update(done=True, result=result)
                self.drakkar.hook("PostToolUse", tool_name=name, tool_input={"file_path": self.absolute(argument)})
            elif kind == "edit":
                _, path, summary, rows, change = step
                tool = {"file_path": self.absolute(path)}
                self.drakkar.hook("PreToolUse", tool_name="Edit", tool_input=tool)
                self.change(change)
                screen.blocks.append(edit_block(path, summary, rows))
                self.drakkar.hook("PostToolUse", tool_name="Edit", tool_input=tool)
                self.wait(0.3)
            elif kind == "write":
                _, path, content = step
                tool = {"file_path": self.absolute(path)}
                self.drakkar.hook("PreToolUse", tool_name="Write", tool_input=tool)
                lines = content.count("\n")
                state = {"done": True, "result": "Wrote %d lines to %s" % (lines, path)}
                try:
                    with open(self.absolute(path), "w") as file:
                        file.write(content)
                except OSError:
                    pass
                screen.blocks.append(tool_block("Write", path, state))
                self.drakkar.hook("PostToolUse", tool_name="Write", tool_input=tool)
                self.wait(0.3)
            elif kind == "mcp":
                _, tool, arguments, shown = step
                name = "mcp__drakkar__" + tool
                state = {}
                screen.blocks.append(tool_block("drakkar - %s (MCP)" % tool, shown, state))
                self.drakkar.hook("PreToolUse", tool_name=name, tool_input=arguments)
                self.wait(0.4)
                state.update(done=True, result=self.drakkar.call(tool, arguments))
                self.drakkar.hook("PostToolUse", tool_name=name, tool_input=arguments)
                self.wait(0.4)
            elif kind == "ask":
                self.ask(step)
            elif kind == "bash":
                self.bash(step[1], step[2])
            elif kind == "say":
                screen.live = None
                screen.blocks.append(say_block(step[1]))
                last = step[1]
                self.wait(0.3)
            elif kind == "done":
                screen.live = None
                screen.busy = False
                screen.blocks.append(done_block(step[1]))
                self.drakkar.hook("Stop", stop_hook_active=False, last_assistant_message=last)
                self.drakkar.status(self.tokens)
                screen.render()
        screen.busy = False
        screen.live = None

    def ask(self, step):
        _, path, rows, change = step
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
        self.change(change)
        screen.blocks.append(edit_block(path, "Updated %s with %s" % (path, self.counts(rows)), rows))
        self.drakkar.hook("PostToolUse", tool_name="Edit", tool_input=tool)
        self.wait(0.2)

    def bash(self, command, seconds):
        state = {"running": "Running… (0s · timeout 10m)"}
        self.screen.blocks.append(tool_block("Bash", command, state))
        self.drakkar.hook("PreToolUse", tool_name="Bash", tool_input={"command": command})
        spin = {"since": self.started, "verb": "Percolating", "tokens": 1900, "offset": 31}
        self.screen.live = spinner_block(spin)
        started = time.time() - 23
        end = time.time() + seconds
        while time.time() < end:
            state["running"] = "Running… (%ds · timeout 10m)" % int(time.time() - started)
            self.wait(0.25)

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

    def change(self, change):
        if not change:
            return
        path, old, new = change
        try:
            with open(os.path.join(self.drakkar.cwd, path)) as file:
                text = file.read()
            if old in text:
                with open(os.path.join(self.drakkar.cwd, path), "w") as file:
                    file.write(text.replace(old, new, 1))
        except OSError:
            pass


def git(*arguments):
    found = subprocess.run(["git"] + list(arguments), capture_output=True, text=True)
    return found.stdout.strip() if found.returncode == 0 else ""


def place():
    top = git("rev-parse", "--show-toplevel")
    if not top:
        return os.path.basename(os.getcwd()), os.getcwd()
    # A workspace lives in <worktrees>/<project>-<hash>/<name>: its project is the main checkout's folder.
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    project = os.path.basename(os.path.dirname(common)) if common.endswith("/.git") else os.path.basename(top)
    return project + ":" + git("rev-parse", "--abbrev-ref", "HEAD"), top


def pick(key, table):
    for candidate in (key, key.split(":")[0] + ":*", key.split(":")[0]):
        if candidate in table:
            return table[candidate]
    return None


def main():
    arguments = sys.argv[1:]
    if any(argument in ("--version", "-p", "--print") for argument in arguments) or arguments[:1] == ["auth"]:
        fallback = os.environ.get("PROMO_CLAUDE_FALLBACK", "")
        os.execv(fallback, [fallback] + arguments)
    session, settings, prompt, resumed = str(uuid.uuid4()), None, None, False
    for index, argument in enumerate(arguments):
        following = arguments[index + 1] if index + 1 < len(arguments) else None
        if argument == "--session-id" and following:
            session = following
        elif argument == "--resume" and following:
            session, resumed = following, True
        elif argument == "--settings":
            settings = following
        elif argument == "--":
            prompt = " ".join(arguments[index + 1:])
            break
    key, top = place()
    home = os.environ.get("PROMO_CLAUDE_HOME", "")
    folder = os.getcwd()
    shown = "~" + folder[len(home):] if home and folder.startswith(home + "/") else folder
    screen = Screen(shown)
    mode = pick(key, MODES)
    screen.mode = mode or "accept"
    drakkar = Drakkar(session, settings, folder)
    turn = pick(key, TURNS) or [("think", 1.0, "Pondering"), ("say", "Done."), ("done", "Brewed for 1s")]
    claude = Session(screen, drakkar, turn, os.environ.get("PROMO_CLAUDE_CUES", "/nonexistent"))

    stdin = sys.stdin.fileno()
    saved = termios.tcgetattr(stdin) if os.isatty(stdin) else None
    if saved:
        tty.setraw(stdin)
    signal.signal(signal.SIGWINCH, lambda *_: screen.render())
    os.write(sys.stdout.fileno(), b"\x1b]0;\xe2\x9c\xb3 Claude Code\x07\x1b[2J\x1b[3J\x1b[H")
    drakkar.hook("SessionStart", source="resume" if resumed else "startup")
    drakkar.status(0)
    screen.render()

    prompts = queue.Queue()
    if prompt and not resumed:
        claude.submit(prompt)
        prompts.put(prompt)

    def work():
        while True:
            prompts.get()
            time.sleep(0.25)
            claude.play()
            screen.render()

    threading.Thread(target=work, daemon=True).start()
    pending = b""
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
                elif pending.startswith(b"\x1b"):
                    pending = pending[3:] if len(pending) >= 3 and pending[1:2] in (b"[", b"O") else pending[1:]
                elif pending[:1] in (b"\r", b"\n"):
                    pending = pending[1:]
                    if screen.dialog:
                        claude.keys.put("enter")
                    elif screen.input.strip() and not screen.busy:
                        text, screen.input = screen.input, ""
                        claude.submit(text)
                        prompts.put(text)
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
