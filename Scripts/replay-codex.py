#!/usr/bin/python3 -I
"""Codex, replayed, for the films and pictures of the scenarios (site-shots).

The app-server, its hooks, sessions and sockets are those of fake-codex.py. Here are what a session does, the steps
CODEX_TURNS of the turns file (REPLAY_CLAUDE_TURNS) give the folder and branch it runs in, and the window, which draws
what Codex 0.180.0 draws on Drakkar's dark terminal: the header, the prompt, tool calls in one dim line, edits with
their first lines, the working line, the question before an edit. Edits change the files, so Drakkar sees the work.
CODEX_LIMITS are what the account used of its five hours and of its week.
"""
import importlib.util
import os
import re
import signal
import subprocess
import sys
import termios
import threading
import time
import tty

sys.dont_write_bytecode = True


def beside(name):
    """The module of the script `name` of this folder."""
    path = os.path.join(os.path.dirname(os.path.realpath(__file__)), name + ".py")
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


fake = beside("fake-codex")
claude = beside("replay-claude")
Line, color, BOLD = claude.Line, claude.color, claude.BOLD

VERSION = "0.180.0"
MODEL, MODEL_SHOWN, EFFORT = claude.CONFIG.get("CODEX_MODEL", ("gpt-6.2-sol", "GPT-6.2 Sol", "medium"))
TURNS = claude.CONFIG.get("CODEX_TURNS", {})
LIMITS = claude.CONFIG.get("CODEX_LIMITS", {"five_hour": (24, 2.2), "seven_day": (31, 100)})
FIRST_REQUEST, NEXT_REQUEST = 14000, 3000

DIM = "\x1b[2m"
ITALIC = "\x1b[3m"
GREEN = "\x1b[32m"
RED = "\x1b[31m"
# Codex mixes its fills from the colours the terminal tells it: here Drakkar's.
SECONDARY = color((141, 145, 150))
COMPOSER = color((68, 68, 68), True)
PROMPT = color((76, 76, 76), True)
ACCENT = (99, 168, 248)
PICKED = color((0, 0, 46)) + color(ACCENT, True) + BOLD
ADDED, REMOVED = color((33, 58, 43), True), color((74, 34, 29), True)
MODEL_COLOR, PLACE_COLOR, NAME_COLOR = color((246, 226, 183)), color((171, 223, 167)), color((137, 180, 250))
RESTING, SHINE = (125, 128, 132), (207, 214, 222)

PYTHON = re.compile(r'(?P<string>[a-z]?"(?:[^"\\]|\\.)*")|(?P<keyword>\b(?:if|not|raise|def|with|return|self)\b)'
                    r"|(?P<call>\b\w+(?=\())|(?P<number>\b\d+\b)")
SYNTAX = {"string": color((166, 227, 161)), "keyword": color((203, 166, 247)), "call": color((137, 180, 250)),
          "number": color((250, 179, 135))}
CODE = color((205, 214, 244))
PREVIEW = 3


class ReplayServer(fake.Server):
    MODELS = [("gpt-6.3-astra", "GPT-6.3-Astra", False), ("gpt-6.2-sol", "GPT-6.2-Sol", False),
              ("gpt-6.1-terra", "GPT-6.1 Terra", False), ("gpt-6-luna", "GPT-6-Luna", False)]
    DEFAULT_MODEL = MODEL
    DEFAULT_EFFORT = EFFORT

    def open(self, client, params):
        return ReplaySession(self, client, params)

    def limits(self):
        now = int(time.time())
        return tuple({"usedPercent": used, "resetsAt": now + int(hours * 3600)}
                     for used, hours in (LIMITS["five_hour"], LIMITS["seven_day"]))


class ReplaySession(fake.Session):
    """The turns of CODEX_TURNS. The window gets the whole view with each change of it."""

    def __init__(self, server, client, params):
        self.key, branch = claude.place()
        self.view = {"cells": [], "since": None, "name": None, "asks": None}
        self.turn_start = 0
        super().__init__(server, client, params)
        self.thread["gitInfo"] = {"sha": claude.git("rev-parse", "HEAD"), "branch": branch, "originUrl": None}

    def print(self, text):
        """The fake's own lines are not Codex's."""

    def show(self, cell=None, **changes):
        if cell:
            self.view["cells"].append(cell)
        self.view.update(changes)
        self.client.send({"method": "replay/view", "params": self.view})

    def start_turn(self, text, word, rest):
        self.turn_start = len(self.view["cells"]) + 1
        self.show({"kind": "prompt", "text": text}, since=time.time())
        super().start_turn(text, word, rest)

    def interrupt(self):
        self.show(since=None, asks=None)
        super().interrupt()

    def answer(self, text, word, rest):
        steps = claude.pick(self.key, TURNS) or [("think", 1.0), ("answer", "Done.", 1)]
        for step in steps:
            getattr(self, "step_" + step[0])(*step[1:])

    def step_title(self, name):
        with self.server.lock:
            self.thread["name"] = name
            self.server.keep(self.thread)
            self.server.broadcast("thread/name/updated", {"threadId": self.thread["id"], "threadName": name})
        self.show(name=name)

    def step_think(self, seconds):
        time.sleep(seconds)
        self.requested(NEXT_REQUEST if self.context_tokens else FIRST_REQUEST)

    def step_read(self, path, seconds):
        command = "sed -n '1,200p' " + path
        cells = self.view["cells"]
        if cells[-1]["kind"] == "tools":
            cells[-1].update(running=True)
            cells[-1]["read"].append(os.path.basename(path))
            self.show()
        else:
            self.show({"kind": "tools", "read": [os.path.basename(path)], "running": True})
        call = {"tool_name": "Bash", "tool_input": {"command": command}, "tool_use_id": "exec-" + path}
        self.hook("PreToolUse", ("Bash",), **call)
        time.sleep(seconds)
        with open(os.path.join(self.cwd, path), encoding="utf-8") as file:
            content = file.read()
        self.hook("PostToolUse", ("Bash",), tool_response=content, **call)
        self.note("commandExecution", command="/bin/zsh -lc " + fake.shlex.quote(command), cwd=self.cwd,
                  status="completed", aggregatedOutput=content, exitCode=0,
                  commandActions=[{"type": "read", "command": command, "name": os.path.basename(path), "path": path}])
        cells[-1].update(running=False)
        self.show()

    def step_say(self, text):
        self.note("agentMessage", text=text, phase="commentary")
        self.show({"kind": "say", "text": text})

    def step_ask_change(self, path, old, new):
        """An edit the user allows first, as with a read-only sandbox."""
        file = os.path.join(self.cwd, path)
        with open(file, encoding="utf-8") as opened:
            before = opened.read()
        after = before.replace(old, new, 1)
        hunks = claude.hunks(before, after)
        patch = "".join("@@\n%s\n" % "\n".join(hunk["lines"]) for hunk in hunks)
        call = {"tool_name": "apply_patch", "tool_use_id": "exec-" + path, "tool_input": {
            "command": "*** Begin Patch\n*** Update File: %s\n%s*** End Patch" % (path, patch)}}
        names = ("apply_patch", "Edit", "Write")
        self.hook("PreToolUse", names, tool_target_is_remote=False, **call)
        self.hook("PermissionRequest", names, **call)
        asked = time.time()
        rows = claude.rows_of(before, after, context=0)
        self.server.set_status(self.thread, "active", ["waitingOnApproval"])
        self.show({"kind": "edit", "path": path, "rows": rows}, asks=file)
        self.wait_for("y")
        self.server.set_status(self.thread, "active")
        self.show(asks=None, since=self.view["since"] + time.time() - asked)
        with open(file, "w", encoding="utf-8") as opened:
            opened.write(after)
        self.hook("PostToolUse", names, tool_target_is_remote=False, tool_response="Exit code: 0\nWall time: 0.0 "
                  "seconds\nOutput:\nSuccess. Updated the following files:\nM %s\n" % path, **call)
        unified = "".join("@@ -%d,%d +%d,%d @@\n%s\n" % (hunk["oldStart"], hunk["oldLines"], hunk["newStart"],
                                                         hunk["newLines"], "\n".join(hunk["lines"])) for hunk in hunks)
        self.note("fileChange", status="completed",
                  changes=[{"path": file, "kind": {"type": "update", "move_path": None}, "diff": unified}])

    def step_answer(self, text, seconds):
        """The end of the turn: its steps fold into one line above the answer."""
        cells = self.view["cells"]
        if len(cells) > self.turn_start:
            cells[self.turn_start:] = [{"kind": "worked", "seconds": seconds, "at": time.strftime("%H:%M")}]
        self.show({"kind": "say", "text": text}, since=None)
        self.finish(text)


def prompt_cell(cell, width):
    lines = [Line().fill(width, PROMPT)]
    for index, part in enumerate(claude.wrap(cell["text"], width - 3)):
        line = Line().add("› ", BOLD + DIM + PROMPT) if index == 0 else Line().add("  ", PROMPT)
        lines.append(line.add(part, PROMPT).fill(width, PROMPT))
    return lines + [Line().fill(width, PROMPT)]


def say_cell(cell, width):
    parts = claude.wrap(cell["text"], width - 3)
    return [Line().add("• " if index == 0 else "  ", DIM).add(part) for index, part in enumerate(parts)]


def tools_cell(cell, width):
    if len(cell["read"]) == 1:
        words = ("Reading " if cell["running"] else "Read ") + cell["read"][0]
    else:
        words = "%d tool calls · Reading %s" % (len(cell["read"]), cell["read"][-1]) if cell["running"] \
            else "Explored files"
    return [Line().add("    ▸ " + words, DIM)]


def edit_cell(cell, width):
    rows = cell["rows"]
    added, removed = (sum(1 for row in rows if row[1] == sign) for sign in "+-")
    lines = [Line().add("• ", DIM).add("Edited", BOLD).add(" %s (" % cell["path"]).add("+%d" % added, GREEN)
             .add(" ").add("-%d" % removed, RED).add(")")]
    digits = max(len(str(row[0])) for row in rows)
    for number, sign, code in rows[:PREVIEW]:
        fill, ink = (ADDED, GREEN) if sign == "+" else (REMOVED, RED)
        line = Line(hang=digits + 6, hang_style=fill).add("    %*d " % (digits, number), DIM + fill)
        line.add(sign, ink + fill)
        for text, style in highlighted(code):
            line.add(text, style + fill)
        lines.append(line.fill(width, fill))
    return lines + [Line().add("    + Show details", DIM)]


def highlighted(code):
    """`code` in Codex's colours: (text, style)."""
    parts, end = [], 0
    for found in PYTHON.finditer(code):
        parts += [(code[end:found.start()], CODE), (found.group(), SYNTAX[found.lastgroup])]
        end = found.end()
    return [part for part in parts + [(code[end:], CODE)] if part[0]]


def worked_cell(cell, width):
    minutes, seconds = divmod(cell["seconds"], 60)
    took = "%dm %ds" % (minutes, seconds) if minutes else "%ds" % seconds
    return [Line().add("▸ Worked for %s • %s" % (took, cell["at"]), DIM)]


CELLS = {"prompt": prompt_cell, "say": say_cell, "tools": tools_cell, "edit": edit_cell, "worked": worked_cell}


class Window:
    def __init__(self, folder):
        home = os.environ.get("REPLAY_CLAUDE_HOME", "")
        self.home = home
        self.folder = self.short(folder)
        self.view = {"cells": [], "since": None, "name": None, "asks": None}
        self.input = ""
        self.choice = 0
        self.lock = threading.RLock()

    def short(self, path):
        """`path` under the user's home as `~/…`: the pictures name no one's home."""
        return "~" + path[len(self.home):] if self.home and path.startswith(self.home + "/") else path

    def take(self, view):
        with self.lock:
            if view["asks"] and not self.view["asks"]:
                self.choice = 0
            self.view = view
        self.render()

    def transcript(self, width):
        lines = [Line(), Line().add("  ").add(">_ ", color(ACCENT)).add("OpenAI Codex", BOLD)
                 .add(" (v%s)" % VERSION, DIM), Line().add("     " + self.folder, DIM)]
        for cell in self.view["cells"]:
            if cell["kind"] != "tools" or cell["running"]:
                lines.append(Line())
            lines += CELLS[cell["kind"]](cell, width)
        return lines

    def working(self):
        elapsed = time.time() - self.view["since"]
        glow = abs((elapsed % 2) - 1)
        dot = tuple(int(43 + (light - 43) * (0.35 + 0.65 * glow)) for light in SHINE)
        line = Line().add("• ", BOLD + color(dot))
        sweep = (elapsed % 4) * 12 - 3
        for index, letter in enumerate("Working"):
            line.add(letter, color(SHINE if abs(index - sweep) <= 1.5 else RESTING))
        minutes, seconds = divmod(int(elapsed), 60)
        took = "%dm %02ds" % (minutes, seconds) if minutes else "%ds" % seconds
        return line.add(" (%s • " % took, DIM).add("esc", BOLD).add(" to interrupt)", DIM)

    def composer(self, width):
        """The lines at the bottom and where the cursor is among them."""
        lines = [Line()]
        if self.view["since"]:
            lines += [self.working(), Line()]
        lines.append(Line().fill(width, COMPOSER))
        parts = claude.typed_lines(self.input, max(width - 3, 10))
        for index, part in enumerate(parts):
            line = Line().add("›" if index == 0 else " ", BOLD + COMPOSER).add(" ", COMPOSER).add(part, COMPOSER)
            lines.append(line.fill(width, COMPOSER))
        cursor = (len(lines) - 1, 3 + len(parts[-1]))
        if not self.input:
            lines[-1].add("Ask Codex to do anything", DIM + COMPOSER)
        status = Line().add("  ").add("%s %s" % (MODEL_SHOWN, EFFORT), MODEL_COLOR).add(" · ", SECONDARY)
        status.add(self.folder, PLACE_COLOR)
        if self.view["name"]:
            status.add(" · ", SECONDARY).add(self.view["name"], NAME_COLOR)
        hints = Line().add("  ").add("←", BOLD).add(" for agents · ", SECONDARY).add("?", BOLD)
        return lines + [Line().fill(width, COMPOSER), status, hints.add(" for shortcuts", SECONDARY)], cursor

    def question(self, width):
        panel = [Line(), Line().add("  Would you like to make the following edits?", BOLD), Line(),
                 Line().add("  Description: ").add("Apply proposed file edits", ITALIC),
                 Line(hang=2).add("  Destination: ").add(self.short(self.view["asks"]), BOLD), Line(), Line()]
        options = [("Yes, proceed", "y"), ("Yes, and don't ask again for these files", "a"),
                   ("No, and tell Codex what to do differently", "esc")]
        for index, (words, key) in enumerate(options):
            if index == self.choice:
                panel.append(Line().add("› %d. %s (%s)" % (index + 1, words, key), PICKED).fill(width, PICKED))
            else:
                panel.append(Line().add("  %d. %s (" % (index + 1, words)).add(key, BOLD).add(")"))
        panel.append(Line())
        for line in panel:
            if line.fill_style is None:
                line.parts = [(style + COMPOSER, text) for style, text in line.parts]
                line.hang_style = COMPOSER
                line.fill(width, COMPOSER)
        hint = Line().add("  Press ", DIM).add("enter", BOLD).add(" to confirm or ", DIM).add("esc", BOLD)
        return [Line()] + panel + [hint.add(" to cancel", DIM)]

    def render(self):
        with self.lock:
            try:
                size = os.get_terminal_size(sys.stdout.fileno())
            except OSError:
                return
            columns, rows = max(size.columns, 20), max(size.lines, 10)
            if self.view["asks"]:
                bottom, cursor = self.question(columns), None
            else:
                bottom, cursor = self.composer(columns)
            if cursor:
                cursor = (sum(len(line.rows(columns)) for line in bottom[:cursor[0]]), cursor[1])
            low = [row for line in bottom for row in line.rows(columns)]
            room = max(rows - len(low), 0)
            high = [row for line in self.transcript(columns) for row in line.rows(columns)]
            high = high[len(high) - room:] if len(high) > room else high + [""] * (room - len(high))
            out = ["\x1b[?2026h\x1b[?25l"]
            for index, row in enumerate((high + low)[:rows]):
                # Erasing after a row that reaches the pane's edge would take its last letter.
                out.append("\x1b[%d;1H\x1b[0m\x1b[K%s\x1b[0m" % (index + 1, row))
            if cursor:
                out.append("\x1b[%d;%dH\x1b[?25h" % (room + cursor[0] + 1, cursor[1]))
            out.append("\x1b[?2026l")
            fake.show("".join(out))


def run_window(options, words):
    cwd = os.path.realpath(options.get("-C") or options.get("--cd") or os.getcwd())
    opening = {"cwd": cwd}
    if words and words[0] in ("resume", "fork"):
        opening[words[0]] = words[1]
        words = words[2:]
    remote = fake.Remote(options["--remote"], "codex-tui")
    window = Window(cwd)
    stdin = sys.stdin.fileno()
    saved = termios.tcgetattr(stdin) if os.isatty(stdin) else None

    def leave(*_):
        if saved:
            termios.tcsetattr(stdin, termios.TCSADRAIN, saved)
        fake.show("\x1b[?2004l\x1b[?1049l\x1b[?25h")
        os._exit(0)

    def listen():
        for message in remote.messages():
            if message.get("method") == "replay/view":
                window.take(message["params"])
            elif message.get("method") == "fake/exit":
                leave()
        leave()

    def tick():
        while True:
            time.sleep(0.1)
            if window.view["since"] and not window.view["asks"]:
                window.render()

    signal.signal(signal.SIGTERM, leave)
    signal.signal(signal.SIGWINCH, lambda *_: window.render())
    if saved:
        tty.setraw(stdin)
    fake.show("\x1b[?1049h\x1b[?2004h\x1b[2J")
    remote.call("fake/open", opening)
    window.render()
    if words:
        remote.request("fake/line", {"text": words[0]})
    threading.Thread(target=listen, daemon=True).start()
    threading.Thread(target=tick, daemon=True).start()
    for key, text in claude.typed(stdin):
        with window.lock:
            if window.view["asks"]:
                if key in ("up", "down"):
                    window.choice = min(max(window.choice + (1 if key == "down" else -1), 0), 2)
                elif key == "enter" and window.choice < 2 or key == "text" and text == "y":
                    remote.request("fake/line", {"text": "y"})
            elif key == "enter" and window.input.strip():
                remote.request("fake/line", {"text": window.input.strip("\n")})
                window.input = ""
            elif key == "erase":
                window.input = window.input[:-1]
            elif key in ("text", "newline"):
                window.input += text
        window.render()
    leave()


if __name__ == "__main__":
    if signal.getsignal(signal.SIGINT) != signal.SIG_IGN:
        signal.signal(signal.SIGINT, signal.SIG_DFL)
    fake.main(ReplayServer, run_window)
