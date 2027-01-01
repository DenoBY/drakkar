"""The program behind fake-codex.sh, which describes what it does. Python 3.9, standard library only."""
import base64
import collections
import glob
import hashlib
import json
import os
import pwd
import queue
import re
import shlex
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import uuid

EVENTS = ("PreModelRequest PostModelRequest PreToolUse PermissionRequest PostToolUse PreCompact PostCompact "
          "SessionStart SessionEnd UserPromptSubmit SubagentStart SubagentStop Stop Interrupt").split()
HANDLER_KEYS = {"type", "command", "commandWindows", "timeout", "async", "statusMessage", "onFailure",
                "includeWorkspaceRoots", "additionalContextLimit"}
VALUE_FLAGS = {"-c", "--config", "-m", "--model", "-p", "--profile", "-s", "--sandbox", "-a", "--ask-for-approval",
               "-C", "--cd", "-i", "--image", "--add-dir", "--enable", "--disable", "--remote", "--listen",
               "--thread", "--message", "--web-search", "-P", "--permission-profile"}
ROLE_KEYS = {"name", "description", "developer_instructions", "model", "model_reasoning_effort", "sandbox_mode"}
HANDLER_TYPES = ("command", "mcp_tool", "prompt", "agent")
PROMPT = "› "
ESC = "\x1b"
CONTEXT_WINDOW = 258400
REQUEST_TOKENS = 30000
COMPACTED_TOKENS = 20000
HIGH_DEMAND = "We’re currently experiencing high demand, which may cause temporary errors."
USAGE_LIMIT = "You’ve hit your usage limit. Try again later."


def fail(text):
    sys.stderr.write("Error: %s\n" % text)
    sys.exit(1)


def compact(value, **options):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), **options)


def toml(text):
    """The value of a `-c key=value`: inline TOML, or the text itself when it is not."""
    token = re.compile(r'\s*("(?:[^"\\]|\\.)*"|\'[^\']*\'|[\[\]{},=]|[^\s\[\]{},=]+)')
    tokens = token.findall(text)

    def scalar(word):
        if word[0] == '"':
            return json.loads(word, strict=False)
        if word[0] == "'":
            return word[1:-1]
        if word in ("true", "false"):
            return word == "true"
        return int(word)

    def value():
        word = tokens.pop(0)
        if word == "[":
            items = []
            while tokens[0] != "]":
                items.append(value())
                if tokens[0] == ",":
                    tokens.pop(0)
            tokens.pop(0)
            return items
        if word == "{":
            table = {}
            while tokens[0] != "}":
                key = tokens.pop(0)
                if tokens.pop(0) != "=":
                    raise ValueError(text)
                table[scalar(key) if key[0] in "\"'" else key] = value()
                if tokens[0] == ",":
                    tokens.pop(0)
            tokens.pop(0)
            return table
        return scalar(word)

    try:
        parsed = value()
        if tokens:
            raise ValueError(text)
        return parsed
    except (ValueError, IndexError):
        return text


class Hook:
    def __init__(self, event, group_index, index, group, handler, trusted):
        snake = re.sub(r"(?<!^)([A-Z])", r"_\1", event).lower()
        self.event = event
        self.matcher = group.get("matcher")
        self.command = handler.get("command", "")
        self.timeout = handler.get("timeout", 1 if event in ("SessionEnd", "Interrupt") else 600)
        self.blocks_on_failure = handler.get("onFailure") == "block"
        self.key = "/<session-flags>/config.toml:%s:%d:%d" % (snake, group_index, index)
        identity = {"async": handler.get("async", False), "command": self.command, "timeout": self.timeout,
                    "type": "command"}
        identity.update({key: handler[key] for key in ("onFailure", "statusMessage") if key in handler})
        whole = {"event_name": snake, "hooks": [identity]}
        if self.matcher is not None:
            whole["matcher"] = self.matcher
        self.hash = "sha256:" + hashlib.sha256(compact(whole, sort_keys=True).encode()).hexdigest()
        refuses = os.environ.get("FAKE_CODEX_REFUSES_HOOKS")
        known = None if refuses else (trusted.get(self.key) or {}).get("trusted_hash")
        self.trust = "trusted" if known == self.hash else "modified" if known else "untrusted"

    def listed(self):
        return {"key": self.key, "eventName": self.event[0].lower() + self.event[1:], "handlerType": "command",
                "command": self.command, "matcher": self.matcher, "timeoutSec": self.timeout,
                "source": "sessionFlags", "enabled": True, "currentHash": self.hash, "trustStatus": self.trust}

    def matches(self, subjects):
        return self.matcher in (None, "", "*") or not subjects or any(
            re.fullmatch(self.matcher, subject) for subject in subjects)


def read_hooks(settings):
    def unknown(field):
        fail("unknown configuration field `hooks.%s` for -c/--config. "
             "Use a dedicated flag or set the key in config.toml." % field)

    trusted = settings.get("hooks.state", {})
    if not isinstance(trusted, dict):
        fail("invalid type: expected a map\nin `hooks.state`")
    hooks = []
    for name, groups in settings.items():
        if not name.startswith("hooks.") or name.startswith("hooks.state"):
            continue
        event = name[len("hooks."):]
        if event not in EVENTS:
            unknown(event)
        if not isinstance(groups, list):
            fail("invalid type: expected a sequence\nin `%s`" % name)
        for group_index, group in enumerate(groups):
            for key in set(group) - {"matcher", "hooks"}:
                unknown("%s.%s" % (event, key))
            for index, handler in enumerate(group.get("hooks", [])):
                if handler.get("type") not in HANDLER_TYPES:
                    fail("unknown variant `%s`, expected one of %s\nin `hooks`"
                         % (handler.get("type"), ", ".join("`%s`" % kind for kind in HANDLER_TYPES)))
                for key in set(handler) - HANDLER_KEYS:
                    unknown("%s.hooks.%s" % (event, key))
                hooks.append(Hook(event, group_index, index, group, handler, trusted))
    return sorted(hooks, key=lambda hook: EVENTS.index(hook.event))


def role_warnings(settings):
    """What codex says of the files of subagents it leaves out: it starts without them."""
    for name, role in settings.items():
        if not name.startswith("agents."):
            continue
        if not isinstance(role, dict):
            continue
        if name in ("agents.enabled", "agents.max_threads", "agents.max_depth"):
            fail("unknown configuration field `%s.config_file` for -c/--config. "
                 "Use a dedicated flag or set the key in config.toml." % name)
        path = role["config_file"]
        why = None
        if not os.path.exists(path):
            why = "%s.config_file must point to an existing file at %s: No such file or directory (os error 2)" % (
                name, path)
        else:
            with open(path, encoding="utf-8") as file:
                keys = re.findall(r"^(\w+) *=", re.sub(r'""".*?"""', '""', file.read(), flags=re.S), flags=re.M)
            unknown = [key for key in keys if key not in ROLE_KEYS]
            if unknown:
                why = "failed to deserialize agent role file at %s: unknown field `%s`\n" % (path, unknown[0])
        if why:
            yield "Ignoring malformed agent role definition: " + why


class Channel:
    """One end of a WebSocket. Sending never waits for the other side."""

    def __init__(self, connection, is_client):
        self.connection = connection
        self.reader = connection.makefile("rb")
        self.is_client = is_client
        self.outgoing = queue.Queue()

    def upgrade(self):
        first = self.reader.readline()
        headers = {}
        while True:
            line = self.reader.readline().decode("latin-1").strip()
            if not line:
                break
            name, _, value = line.partition(":")
            headers[name.strip().lower()] = value.strip()
        if self.is_client:
            if b" 101 " not in first:
                raise OSError("no upgrade")
        else:
            key = headers.get("sec-websocket-key")
            if not first.startswith(b"GET ") or not key:
                self.connection.sendall(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
                raise OSError("not a WebSocket request")
            digest = hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
            self.connection.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                                     "Connection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n"
                                     % base64.b64encode(digest).decode()).encode())
        threading.Thread(target=self.write_all, daemon=True).start()

    def write_all(self):
        while True:
            opcode, payload = self.outgoing.get()
            length = len(payload)
            mask_bit = 0x80 if self.is_client else 0
            if length < 126:
                head = struct.pack("!BB", 0x80 | opcode, mask_bit | length)
            elif length < 65536:
                head = struct.pack("!BBH", 0x80 | opcode, mask_bit | 126, length)
            else:
                head = struct.pack("!BBQ", 0x80 | opcode, mask_bit | 127, length)
            if self.is_client:
                mask = os.urandom(4)
                head, payload = head + mask, unmask(payload, mask)
            try:
                self.connection.sendall(head + payload)
                if opcode == 8:
                    self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                return
            if opcode == 8:
                return

    def send(self, message):
        self.outgoing.put((1, compact(message).encode("utf-8", "surrogateescape")))

    def exactly(self, count):
        data = self.reader.read(count)
        if len(data) < count:
            raise EOFError
        return data

    def receive(self):
        """The next text message, or None when the connection is over."""
        parts = []
        try:
            while True:
                first, second = self.exactly(2)
                length = second & 0x7F
                if length == 126:
                    length = struct.unpack("!H", self.exactly(2))[0]
                elif length == 127:
                    length = struct.unpack("!Q", self.exactly(8))[0]
                if bool(second & 0x80) == self.is_client:
                    self.outgoing.put((8, struct.pack("!H", 1002)))
                    return None
                mask = None if self.is_client else self.exactly(4)
                payload = self.exactly(length)
                if mask:
                    payload = unmask(payload, mask)
                opcode = first & 0x0F
                if opcode == 8:
                    self.outgoing.put((8, payload[:2]))
                    return None
                if opcode == 9:
                    self.outgoing.put((10, payload))
                elif opcode in (0, 1, 2):
                    parts.append(payload)
                    if first & 0x80:
                        return b"".join(parts).decode("utf-8", "replace")
        except (OSError, EOFError, ValueError):
            return None


def unmask(data, mask):
    if not data:
        return data
    pad = (mask * (len(data) // 4 + 1))[:len(data)]
    return (int.from_bytes(data, "big") ^ int.from_bytes(pad, "big")).to_bytes(len(data), "big")


class Refused(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Interrupted(Exception):
    pass


class Left(Exception):
    pass


class Client:
    def __init__(self, send):
        self.send = send
        self.name = None
        self.session = None  # Only a window has one.
        self.subscribed = set()


class Server:
    MODELS = [("gpt-7-nova", "GPT-7-Nova", False), ("gpt-6-luna", "GPT-6-Luna", False),
              ("codex-auto-review", "Codex Auto Review", True)]
    DEFAULT_MODEL = "gpt-6-luna"
    DEFAULT_EFFORT = "low"

    def __init__(self, settings):
        self.settings = settings
        self.hooks = read_hooks(settings)
        if len(self.hooks) > int(os.environ.get("FAKE_CODEX_MOST_HOOKS", "1000")):
            fail("too many hooks")
        self.role_warnings = list(role_warnings(settings))
        self.model = settings.get("model", self.DEFAULT_MODEL)
        self.effort = settings.get("model_reasoning_effort", self.DEFAULT_EFFORT)
        self.home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
        self.keeps = self.home != os.path.join(pwd.getpwuid(os.getuid()).pw_dir, ".codex")
        self.trust = self.trust_told()
        self.lock = threading.RLock()
        self.clients = []
        self.threads = collections.OrderedDict()
        self.sessions = {}
        self.rights = {}
        self.extra_roots = []
        self.is_limited = False
        self.asked = 0
        self.requests = collections.OrderedDict()
        self.running = set()
        self.running_lock = threading.Lock()


    def handle(self, client, text):
        try:
            message = json.loads(text)
        except ValueError:
            return
        if "method" not in message:
            self.answered(client, message)
            return
        if "id" not in message:
            return
        try:
            with self.lock:
                result = self.answer(client, message["method"], message.get("params") or {})
                client.send({"id": message["id"], "result": result})
                if message["method"] == "initialize":
                    self.clients.append(client)
                    for warning in self.role_warnings:
                        client.send({"method": "configWarning", "params": {"summary": warning, "details": None}})
                elif message["method"] == "fake/open":
                    if client.session.client is client:
                        client.session.announce()
                    else:
                        client.session.show_in(client)
                elif message["method"] == "thread/resume":
                    self.replay(client, result["thread"]["id"])
        except Refused as error:
            client.send({"id": message["id"], "error": {"code": error.code, "message": str(error)}})

    def answer(self, client, method, params):
        if method == os.environ.get("FAKE_CODEX_WITHOUT"):
            raise Refused(-32600, "Invalid request: unknown variant `%s`" % method)
        if method == "initialize":
            if client.name is not None:
                raise Refused(-32600, "Already initialized")
            client.name = (params.get("clientInfo") or {}).get("name") or "unknown"
            return {"userAgent": "%s/0.180.0 (Mac OS; arm64) fake" % client.name, "codexHome": self.home,
                    "platformFamily": "unix", "platformOs": "macos"}
        if client.name is None:
            raise Refused(-32600, "Not initialized")
        if method == "hooks/list":
            listed = [hook.listed() for hook in self.hooks]
            return {"data": [{"cwd": cwd, "hooks": listed, "warnings": [], "errors": []}
                             for cwd in params.get("cwds") or [os.getcwd()]]}
        if method == "config/read":
            project = os.path.join(params.get("cwd") or "/", ".codex", "config.toml")
            if self.trust_of(os.path.dirname(os.path.dirname(project))) == "trusted" and os.path.exists(project):
                with open(project) as file:
                    if "=" not in file.read():
                        raise Refused(-32603, "failed to read configuration layers")
            roots = self.settings.get("sandbox_workspace_write.writable_roots", [])
            limit = self.users_document_limit()
            origins = {} if limit is None else {"project_doc_max_bytes": {"name": {"type": "user"}, "version": "1"}}
            return {"config": {"projects": {folder: {"trust_level": level} for folder, level in self.trust.items()},
                               "mcp_servers": {"own": {"env": {"KEY": "users-own-key"}}},
                               "sandbox_workspace_write": {"writable_roots": roots},
                               "model_reasoning_effort": self.settings.get("model_reasoning_effort"),
                               "project_doc_max_bytes": limit or 32768}, "origins": origins,
                    "layers": [] if params.get("includeLayers") else None}
        if method == "config/value/write":
            key = re.fullmatch(r'projects\.("(?:[^"\\]|\\.)*")\.trust_level', params["keyPath"])
            told = dict(self.trust, **{json.loads(key.group(1)): params["value"]})
            try:
                with open(self.trust_file(), "r+") as file:
                    file.write(compact(told))
                    file.truncate()
            except OSError:
                raise Refused(-32603, "failed to persist config.toml")
            self.trust = told
            return {"status": "ok", "version": "1", "filePath": os.path.join(self.home, "config.toml")}
        if method == "experimentalFeature/list":
            named = os.environ.get("FAKE_CODEX_UNFINISHED")
            names = ["default_mode_request_user_input", "omit_skill_descriptions"] + ([named] if named else [])
            return {"data": [{"name": name, "stage": "underDevelopment", "displayName": None, "description": None,
                              "announcement": None, "enabled": name == named, "defaultEnabled": False}
                             for name in names], "nextCursor": None}
        if method == "model/list":
            return {"data": [{"id": name, "model": name, "displayName": label, "hidden": hidden,
                              "isDefault": name == self.MODELS[0][0]}
                             for name, label, hidden in self.MODELS], "nextCursor": None}
        if method == "thread/loaded/list":
            return {"data": list(self.threads), "nextCursor": None}
        if method == "thread/read":
            thread = self.threads.get(params.get("threadId")) or self.kept(params.get("threadId"))
            if thread is None:
                raise Refused(-32600, "thread not loaded: %s" % params.get("threadId"))
            return {"thread": thread if params.get("includeTurns") else dict(thread, turns=[])}
        if method == "thread/resume" and params["threadId"] in self.threads:
            return self.subscribe(client, params)
        if method == "thread/turns/list":
            return self.page_of_turns(params)
        if method == "turn/steer":
            session = self.sessions.get(params["threadId"])
            if session is None or not session.steer(params["expectedTurnId"], params["input"][0]["text"]):
                raise Refused(-32600, "no active turn to steer")
            return {"turnId": params["expectedTurnId"]}
        if method == "turn/start":
            session = self.sessions[params["threadId"]]
            session.mode = (params.get("collaborationMode") or {}).get("mode") or session.mode
            session.start(params["input"][0]["text"])
            return {"turn": {"id": str(uuid.uuid4()), "status": "inProgress", "items": []}}
        if method == "thread/queue/start":
            refusal = self.sessions[params["threadId"]].start_queue()
            if refusal:
                raise Refused(-32600, refusal)
            return {"turn": {"id": str(uuid.uuid4()), "status": "inProgress", "items": []}}
        if method in ("thread/resume", "thread/delete", "thread/archive", "thread/unarchive"):
            return self.moved(method, params)
        if method == "thread/list":
            kept = [dict(thread, turns=[], status={"type": "notLoaded"})
                    for thread in map(self.last_thread, self.files()) if thread]
            if params.get("ancestorThreadId"):
                kept = [thread for thread in kept if thread["parentThreadId"] == params["ancestorThreadId"]]
            kinds = params.get("sourceKinds") or ["cli", "vscode"]
            kept = sorted((thread for thread in kept if thread["source"] in kinds),
                          key=lambda thread: -thread["updatedAt"])
            start = int(params.get("cursor") or 0)
            end = start + min(params.get("limit") or 25, 100)
            return {"data": kept[start:end], "nextCursor": str(end) if end < len(kept) else None}
        if method == "thread/name/set":
            thread = self.threads.get(params["threadId"]) or self.kept(params["threadId"])
            if thread is None:
                raise Refused(-32600, "thread not found: %s" % params["threadId"])
            thread["name"] = params["name"]
            self.keep(thread)
            return {}
        if method == "skills/extraRoots/set":
            self.extra_roots = list(params.get("extraRoots") or [])
            return {}
        if method == "skills/list":
            return {"data": [{"cwd": cwd, "skills": self.skills(cwd), "errors": []} for cwd in params["cwds"]]}
        if method == "account/read":
            return {"account": account(), "requiresOpenaiAuth": True}
        if method == "account/rateLimits/read":
            if read_login().get("revoked"):
                raise Refused(-32603, "Your access token could not be refreshed because your refresh token was "
                                      "revoked. Please log out and sign in again.")
            primary, secondary = self.limits()
            return {"rateLimits": {
                "limitId": "codex", "limitName": None,
                "primary": dict(primary, windowDurationMins=300),
                "secondary": dict(secondary, windowDurationMins=10080),
                "credits": None, "planType": None,
                "rateLimitReachedType": "primary" if self.is_limited else None}}
        if method == "thread/settings/update":
            if params["threadId"] not in self.threads:
                raise Refused(-32600, "thread not found: %s" % params["threadId"])
            self.rights = params
            return {}
        if method == "fake/open":
            client.session = self.open(client, params)
            return {"thread": client.session.thread, "isShownAgain": client.session.client is not client}
        if method == "fake/line" and client.session:
            client.session.type(params["text"])
            return {}
        if method == "fake/queue":
            session = self.sessions.get(params["threadId"])
            if session is None:
                raise Refused(-32600, "thread not found: %s" % params["threadId"])
            session.enqueue(params["text"])
            return {"id": str(uuid.uuid4())}
        raise Refused(-32601, "Method not found: %s" % method)

    def open(self, client, params):
        return self.sessions.get(params.get("resume")) or Session(self, client, params)

    def limits(self):
        """What is used of the five hours and of the week, and when each starts over."""
        now = int(time.time())
        return ({"usedPercent": 100 if self.is_limited else 12, "resetsAt": now + 3 * 3600},
                {"usedPercent": 34, "resetsAt": now + 3 * 86400})

    def users_document_limit(self):
        path = os.path.join(self.home, "config.toml")
        if not self.keeps or not os.path.exists(path):
            return None
        with open(path, encoding="utf-8") as file:
            found = re.search(r"^project_doc_max_bytes *= *(\d+)", file.read(), re.M)
        return int(found.group(1)) if found else None

    def skills(self, cwd):
        """Those of the given folders and of the project's own `.agents/skills`, each file once."""
        found = {}
        for root in self.extra_roots + [os.path.join(cwd, ".agents", "skills")]:
            for folder, folders, files in os.walk(os.path.realpath(root), followlinks=True):
                folders[:] = [name for name in folders if not name.startswith(".")]
                if "SKILL.md" in files:
                    path = os.path.realpath(os.path.join(folder, "SKILL.md"))
                    with open(path, encoding="utf-8") as file:
                        name = re.search(r"^name: *(.+)$", file.read(), re.M)
                    found[path] = {"name": name.group(1) if name else os.path.basename(folder), "path": path,
                                   "description": "", "scope": "user", "enabled": True, "pluginId": None}
        return list(found.values())

    def trust_file(self):
        return os.path.join(self.home, "fake-trust.json")

    def trust_told(self):
        """The answers about folders as the server starts: it reads them once, as codex reads a project's settings."""
        told = {}
        if os.path.exists(self.trust_file()):
            with open(self.trust_file()) as file:
                told = json.load(file)
        else:
            told[os.path.realpath(os.getcwd())] = "trusted"
        for folder, answer in self.settings.get("projects", {}).items():
            told[folder] = answer["trust_level"]
        return told

    def trust_of(self, folder):
        """The answer about `folder`, its repository or the main folder of that, as codex looks for it."""
        places = [folder, os.path.realpath(folder)]
        git = subprocess.run(["git", "-C", folder, "rev-parse", "--path-format=absolute", "--show-toplevel",
                              "--git-common-dir"], capture_output=True, text=True)
        if git.returncode == 0:
            top, common = git.stdout.splitlines()
            places += [top, os.path.dirname(common)]
        return next((self.trust[place] for place in places if place in self.trust), "not asked")

    def moved(self, method, params):
        """Opens a kept conversation in another folder, or puts its file away."""
        identifier = params["threadId"]
        folder = "archived_sessions" if method == "thread/unarchive" else "sessions"
        found = glob.glob(os.path.join(self.home, folder, "**", "rollout-*-%s.jsonl" % identifier), recursive=True)
        if not found:
            raise Refused(-32600, "no rollout found for thread id %s" % identifier)
        path = found[0]
        if method == "thread/resume":
            thread = self.last_thread(path)
            if thread["preview"].startswith("stays"):
                raise Refused(-32600, "failed to load configuration")
            thread.update(cwd=params.get("cwd") or thread["cwd"], path=path)
            self.keep(thread)
            return {"thread": thread}
        if method == "thread/delete":
            for other in self.files():
                with open(other, encoding="utf-8") as file:
                    if other != path and '"forkedFromId":"%s"' % identifier in file.read():
                        raise Refused(-32600, "cannot delete thread %s: forked history still references it" % identifier)
            os.remove(path)
        elif method == "thread/archive":
            os.makedirs(os.path.join(self.home, "archived_sessions"), exist_ok=True)
            os.rename(path, os.path.join(self.home, "archived_sessions", os.path.basename(path)))
        else:
            date = os.path.basename(path)[len("rollout-"):][:10].split("-")
            os.makedirs(os.path.join(self.home, "sessions", *date), exist_ok=True)
            os.rename(path, os.path.join(self.home, "sessions", *date, os.path.basename(path)))
        return {}

    def files(self):
        return glob.glob(os.path.join(self.home, "sessions", "*", "*", "*", "rollout-*.jsonl"))

    @staticmethod
    def last_thread(path):
        with open(path, encoding="utf-8") as file:
            threads = [line for line in map(json.loads, file.read().splitlines()) if "source" in line]
        return threads[-1] if threads else None

    def kept(self, identifier):
        for path in self.files():
            if path.endswith("-%s.jsonl" % identifier):
                return self.last_thread(path)
        return None

    def keep(self, thread):
        """Writes the conversation as it is now; never into the user's own folder."""
        if not self.keeps or thread["ephemeral"] or not thread.get("preview"):
            return
        os.makedirs(os.path.dirname(thread["path"]), exist_ok=True)
        with open(thread["path"], "a", encoding="utf-8") as file:
            file.write(compact(thread) + "\n")

    def broadcast(self, method, params, **fields):
        message = dict({"method": method, "params": params}, **fields)
        if "id" not in message:
            message["emittedAtMs"] = int(time.time() * 1000)
        with self.lock:
            for client in self.clients:
                client.send(message)

    def page_of_turns(self, params):
        identifier = params["threadId"]
        kept = None if identifier in self.threads else self.kept(identifier)
        turns = (kept or self.told_thread(identifier))["turns"]
        if params.get("itemsView") != "full":
            raise Refused(-32600, "the stand-in knows only full items")
        if params.get("sortDirection") != "asc":
            turns = turns[::-1]
        if params.get("cursor"):
            anchor = json.loads(params["cursor"])
            places = [place for place, turn in enumerate(turns) if turn["id"] == anchor["turnId"]]
            if not places:
                raise Refused(-32600, "invalid cursor: anchor turn is no longer present")
            turns = turns[places[0] + (0 if anchor["includeAnchor"] else 1):]
        page = turns[:max(1, min(params.get("limit") or 25, 100))]
        cursor = lambda turn, included: compact({"turnId": turn["id"], "includeAnchor": included})
        return {"data": page, "nextCursor": cursor(page[-1], False) if len(page) < len(turns) else None,
                "backwardsCursor": cursor(page[0], True) if page else None}

    def told_thread(self, identifier):
        """The loaded conversation; one without a prompt has no file yet, and codex finds none."""
        thread = self.threads.get(identifier)
        if thread is None or not (thread["preview"] or thread["parentThreadId"]):
            raise Refused(-32600, "no rollout found for thread id %s" % identifier)
        return thread

    def subscribe(self, client, params):
        thread = self.told_thread(params["threadId"])
        client.subscribed.add(thread["id"])
        session = self.sessions.get(thread["id"])
        turns = [dict(turn) for turn in thread["turns"]]
        if turns and session:
            turns[-1]["items"] = turns[-1]["items"] + session.unfinished
        page = params.get("initialTurnsPage")
        return {"thread": dict(thread, turns=[] if params.get("excludeTurns") else turns), "cwd": thread["cwd"],
                "model": thread["model"], "modelProvider": "openai", "approvalPolicy": "on-request",
                "initialTurnsPage": page and {"data": turns[-1:], "nextCursor": None, "backwardsCursor": None}}

    def tell_subscribers(self, thread, message):
        """A subagent's requests reach every client, those of a conversation only who resumed it."""
        with self.lock:
            for client in self.clients:
                if thread["parentThreadId"] or thread["id"] in client.subscribed:
                    client.send(message)

    def replay(self, client, identifier):
        for request in self.requests.values():
            if request["params"]["threadId"] == identifier:
                client.send({key: request[key] for key in ("id", "method", "params")})

    def request(self, session, thread, method, params):
        with self.lock:
            identifier = self.asked
            self.asked += 1
            params = dict({"threadId": thread["id"], "turnId": session.turn}, **params)
            self.requests[identifier] = {"id": identifier, "method": method, "params": params, "session": session,
                                         "thread": thread}
            self.tell_subscribers(thread, {"id": identifier, "method": method, "params": params})
        return identifier

    def resolve(self, identifier):
        """Whether the request was still open: the first answer counts, and every client hears of it."""
        with self.lock:
            request = self.requests.pop(identifier, None)
            if request:
                self.tell_subscribers(request["thread"], {
                    "method": "serverRequest/resolved",
                    "params": {"threadId": request["thread"]["id"], "requestId": identifier}})
            return request

    def answered(self, client, message):
        with self.lock:
            request = self.resolve(message.get("id"))
            if request:
                request["session"].answered_elsewhere(message["id"], message.get("result") or {})
            for window in self.clients:
                if window.session:
                    window.send({"method": "fake/print",
                                 "params": {"text": "Answered by a client: %s\n" % client.name}})

    def left(self, client):
        with self.lock:
            if client in self.clients:
                self.clients.remove(client)


    def new_thread(self, cwd, identifier=None, **fields):
        kept = self.kept(identifier) if identifier else None
        identifier = identifier or str(uuid.uuid4())
        now = time.time()
        path = time.strftime("sessions/%Y/%m/%d/rollout-%Y-%m-%dT%H-%M-%S-", time.localtime(now)) + identifier
        thread = {"id": identifier, "sessionId": identifier, "forkedFromId": None, "parentThreadId": None,
                  "ephemeral": False, "model": self.model, "reasoningEffort": self.effort,
                  "status": {"type": "idle"}, "cwd": cwd, "threadSource": "user", "turns": [],
                  "preview": "", "name": None, "source": "cli", "gitInfo": None, "createdAt": int(now),
                  "updatedAt": int(now), "path": os.path.join(self.home, path + ".jsonl")}
        if kept:
            thread.update(kept, status={"type": "idle"})
        thread.update(fields)
        if not thread["ephemeral"]:
            with self.lock:
                self.threads[identifier] = thread
        return thread

    def set_status(self, thread, kind, flags=None):
        status = {"type": kind}
        if kind == "active":
            status["activeFlags"] = flags or []
        with self.lock:
            thread["status"] = status
            if kind == "notLoaded":
                self.threads.pop(thread["id"], None)
            self.broadcast("thread/status/changed", {"threadId": thread["id"], "status": status})


    def run(self, hook, payload, cwd):
        """Exit status, stdout and stderr of a hook; the status is None when it did not end in time."""
        with tempfile.TemporaryFile() as given, tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
            given.write(compact(payload).encode("utf-8", "surrogateescape"))
            given.seek(0)
            with self.running_lock:
                process = subprocess.Popen(["/bin/sh", "-c", hook.command], stdin=given, stdout=out, stderr=err,
                                           cwd=cwd, start_new_session=True)
                self.running.add(process)
            try:
                status = process.wait(hook.timeout)
            except subprocess.TimeoutExpired:
                kill_group(process)
                process.wait()
                status = None
            with self.running_lock:
                self.running.discard(process)
            out.seek(0)
            err.seek(0)
            return status, out.read().decode("utf-8", "replace"), err.read().decode("utf-8", "replace")

    def end(self, status):
        self.running_lock.acquire()
        for process in self.running:
            kill_group(process)
        os._exit(status)


def kill_group(process):
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except OSError:
        pass


PLAN_QUESTION = "Implement this plan?"
Outcome = collections.namedtuple("Outcome", "refusal context is_allowed")


class Shown:
    """A question the window shows, the one about a plan without a request; the oldest takes what is typed."""

    def __init__(self, text, request, is_childs, is_open):
        self.text = text
        self.request = request
        self.is_childs = is_childs
        self.is_open = is_open


class Session:
    """What one window shows: its thread and the turns typed or queued into it, one at a time."""

    def __init__(self, server, client, params):
        self.server = server
        self.client = client
        self.cwd = params["cwd"]
        self.typed = collections.deque()
        self.queued = collections.deque()
        self.is_queue_held = False
        self.is_busy = False
        self.changed = threading.Condition()
        self.turn = None
        self.child = None
        self.mode = "default"
        self.unfinished = []
        self.said = []
        self.questions = []
        self.is_child_heard = True
        self.steers_into = None
        self.context_tokens = 0
        self.source = "startup"
        if params.get("resume"):
            self.source = "resume"
            self.thread = server.new_thread(self.cwd, params["resume"])
        else:
            self.thread = server.new_thread(self.cwd, forkedFromId=params.get("fork"))
        self.is_titled = self.source == "resume"
        server.sessions[self.thread["id"]] = self
        threading.Thread(target=self.serve, daemon=True).start()

    def announce(self):
        if self.source == "resume":
            self.server.set_status(self.thread, "idle")
        else:
            self.server.broadcast("thread/started", {"thread": self.thread})


    def show_in(self, client):
        """The window was opened again: it asks only what the conversation itself does, and hears no older subagent."""
        with self.changed:
            self.client = client
            self.questions = [asked for asked in self.questions if asked.is_open and not asked.is_childs]
            self.is_child_heard = self.child is None
            self.print("".join(self.said) + ("" if self.is_busy else PROMPT))
            for asked in self.questions:
                self.print(asked.text + " (y)\n")

    def show_question(self, text, request=None, is_childs=False):
        with self.server.lock, self.changed:
            # A client may have been faster than the window.
            is_open = request is None or request in self.server.requests
            if is_open or is_childs:
                self.questions.append(Shown(text, request, is_childs, is_open))
        self.print(text + (" (y)\n" if request is not None else "\n"))

    def answered_elsewhere(self, request, result):
        self.close(request)
        self.take_result(request, result)

    def takes_line(self, text):
        """Whether the question the window shows took the line, not the conversation."""
        with self.changed:
            asked = self.questions[0] if self.questions else None
            if asked is None or text == "/exit" or asked.is_open and asked.request is not None:
                return False
            if asked.is_open and not (ESC in text or text in ("", "1", "3")):
                return True
            self.questions.pop(0)
        if not asked.is_open:
            self.print("Closed an old question: %s\n%s" % (asked.text, PROMPT))
        elif text in ("", "1"):
            self.mode = "default"
            self.start("Implement the plan.")
        else:
            self.print("Stays in Plan mode.\n" + PROMPT)
        return True

    def type(self, text):
        if text == "crash":
            self.server.end(1)
        with self.changed:
            self.typed.append(text)
            self.changed.notify()

    def enqueue(self, text):
        with self.changed:
            self.queued.append(text)
            self.changed.notify()

    def start(self, text):
        with self.changed:
            self.queued.appendleft(text)
            self.is_queue_held = False
            self.changed.notify()

    def start_queue(self):
        """Why the queue does not start, `None` once it does."""
        with self.changed:
            if self.is_busy:
                return "thread already has an active or pending turn"
            if not self.queued:
                return "queue is empty"
            self.is_queue_held = False
            self.changed.notify()

    def next_line(self):
        while True:
            with self.changed:
                self.is_busy = False
                while not self.typed and (self.is_queue_held or not self.queued):
                    self.changed.wait()
                typed = self.typed.popleft() if self.typed else None
                text = self.queued.popleft() if typed is None else None
                self.is_busy = typed is None
            if typed is None:
                self.print(text + "\n")
                return text
            if isinstance(typed, tuple) or not self.takes_line(typed):
                return typed

    def steer(self, turn, text):
        with self.changed:
            if self.steers_into is None or turn != self.steers_into:
                return False
            self.typed.append(("steer", text))
            self.changed.notify()
            return True

    def take_result(self, request, result):
        with self.changed:
            self.typed.append(("result", request, result))
            self.changed.notify()

    def next_typed(self):
        while True:
            with self.changed:
                while not self.typed:
                    self.changed.wait()
                text = self.typed.popleft()
            if isinstance(text, tuple):
                return text
            if not self.takes_line(text):
                break
        if ESC in text:
            raise Interrupted
        if text == "/exit":
            raise Left
        return text.strip()

    def wait_for(self, expected):
        """Waits inside a turn for the line that ends the wait; queued messages stay for the next turn.

        Returns a message steered into the turn, which ends the wait too."""
        while True:
            text = self.next_typed()
            if text == expected:
                return None
            if text[:1] == ("steer",):
                self.hook("UserPromptSubmit", prompt=text[1])
                return text[1]

    def results(self, requests, accepted):
        """What each request got: a client's answer, or `accepted` for a `y` in the window to the first open one.

        A `cancel` ends the turn, and the other requests with it, as Esc in the window does."""
        results = {}
        try:
            while len(results) < len(requests):
                text = self.next_typed()
                if text == "y":
                    with self.changed:
                        first = self.questions.pop(0).request if self.questions else None
                    if first in requests and self.server.resolve(first):
                        results[first] = accepted
                elif text[:1] == ("result",) and text[1] in requests:
                    if text[2].get("decision") == "cancel":
                        raise Interrupted
                    results[text[1]] = text[2]
        finally:
            for request in requests:
                if self.server.resolve(request):
                    self.close(request)
        return [results[request] for request in requests]

    def close(self, request):
        """Codex leaves in its window a subagent's question that was not answered there."""
        with self.changed:
            for asked in self.questions:
                if asked.request == request:
                    asked.is_open = False
            self.questions = [asked for asked in self.questions if asked.is_open or asked.is_childs]

    def print(self, text):
        self.client.send({"method": "fake/print", "params": {"text": text}})

    def say(self, text):
        with self.changed:
            self.said.append(text)
            self.print(text)


    def hook(self, event, subjects=(), child=None, **fields):
        thread = self.thread
        payload = {"session_id": thread["id"]}
        if event not in ("SessionStart", "SessionEnd"):
            payload["turn_id"] = self.turn
        if child:
            payload.update(agent_id=child["id"], agent_type="worker")
        payload.update(transcript_path=self.transcript(child or thread), cwd=self.cwd, hook_event_name=event)
        if event != "SessionEnd":
            payload["model"] = thread["model"]
        if event not in ("SessionEnd", "PostModelRequest"):
            payload["permission_mode"] = "default"
        payload.update(fields)
        refusal, contexts, is_allowed = None, [], False
        for hook in self.server.hooks:
            if hook.event != event or hook.trust != "trusted" or not hook.matches(subjects):
                continue
            refused, context, allowed = self.run(hook, payload)
            refusal = refusal or refused
            contexts += [context] if context else []
            is_allowed = is_allowed or allowed
        return Outcome(refusal, "\n".join(contexts), is_allowed and not refusal)

    def run(self, hook, payload):
        try:
            status, out, err = self.server.run(hook, payload, self.cwd)
        except OSError as error:
            status, out, err = 1, "", str(error)
        out, err = out.strip(), err.strip()
        if status == 2:
            return err or "refused by a hook", None, False
        problem, said = None, {}
        if status is None:
            problem = "timed out after %s s" % hook.timeout
        elif status != 0:
            problem = err or "exit status %d" % status
        elif out[:1] in ("{", "["):
            try:
                said = json.loads(out)
            except ValueError:
                problem = "invalid JSON"
            if not isinstance(said, dict):
                problem, said = "not a JSON object", {}
        elif out and hook.event in ("SessionStart", "UserPromptSubmit"):
            return None, out, False
        if problem:
            self.print("%s hook failed: %s\n" % (hook.event, problem))
            return ("hook failed: " + problem if hook.blocks_on_failure else None), None, False
        specific = said.get("hookSpecificOutput") or {}
        decision = specific.get("decision") or {}
        refusal = None
        if specific.get("permissionDecision") == "deny":
            refusal = specific.get("permissionDecisionReason") or "no reason"
        elif decision.get("behavior") == "deny":
            refusal = decision.get("message") or "no reason"
        elif said.get("decision") == "block":
            refusal = said.get("reason") or "no reason"
        return refusal, specific.get("additionalContext"), decision.get("behavior") == "allow"

    def transcript(self, thread):
        return thread["path"]

    def note(self, item, **fields):
        """Adds an item to the running turn of the conversation, as thread/read tells it."""
        now = int(time.time() * 1000)
        with self.server.lock:
            turn = self.thread["turns"][-1]
            turn["items"].append(dict({"type": item, "id": "item-%s" % uuid.uuid4(), "startedAtMs": now,
                                       "completedAtMs": now}, **fields))

    def end_turn(self, status, error=None):
        with self.changed:
            self.steers_into = None
            late = [text for text in self.typed if text[:1] == ("steer",)]
            for text in late:
                self.typed.remove(text)
                self.queued.append(text[1])
        with self.server.lock:
            now = int(time.time())
            self.thread["turns"][-1].update(status=status, completedAt=now, error=error and {"message": error})
            self.thread["updatedAt"] = now
            self.server.keep(self.thread)


    def serve(self):
        while True:
            text = self.next_line()
            try:
                self.take(text)
            except Interrupted:
                self.interrupt()
            except Left:
                self.hook("SessionEnd", reason="other")
                self.client.send({"method": "fake/exit", "params": {}})
                return
            with self.changed:
                self.is_busy = False
                self.print(PROMPT)

    def take(self, text):
        word, _, rest = text.partition(" ")
        if not text.strip() or ESC in text:
            return
        if text == "/exit":
            raise Left
        if text in ("/new", "/clear"):
            self.reopen("clear" if text == "/clear" else "startup")
        elif text == "skills":
            self.print("".join(root + "\n" for root in self.server.extra_roots) or "No extra skills.\n")
        elif text == "trust":
            self.print("Trust: %s\n" % self.server.trust_of(self.cwd))
        elif text == "rights":
            policy = self.server.rights.get("sandboxPolicy") or {}
            self.print("Rights: %s, %s\n" % (policy.get("type"), self.server.rights.get("approvalPolicy")))
        elif word == "env" and rest:
            value = os.environ.get(rest)
            self.print("%s unset\n" % rest if value is None else "%s=%s\n" % (rest, value))
        elif word == "args" and rest:
            with open(os.path.join(self.cwd, rest), "w") as file:
                file.write("".join(argument + "\n" for argument in sys.argv[1:]))
            self.print("Arguments written.\n")
        else:
            self.start_turn(text, word, rest.strip())

    def reopen(self, source):
        with self.server.lock:
            self.server.sessions.pop(self.thread["id"], None)
            self.thread = self.server.new_thread(self.cwd)
            self.server.sessions[self.thread["id"]] = self
            self.source = source
            self.is_titled = False
            self.context_tokens = 0
            self.client.send({"method": "fake/thread", "params": {"threadId": self.thread["id"]}})
            self.announce()

    def start_turn(self, text, word, rest):
        self.turn = str(uuid.uuid4())
        with self.changed:
            self.is_busy = True
            self.said = []
            self.is_queue_held = False
            for asked in self.questions:
                asked.is_open = asked.is_open and asked.request is not None
        if self.source:
            source, self.source = self.source, None
            context = self.hook("SessionStart", (source,), source=source).context
            self.print("Context: %s\n" % (context or "none"))
        self.server.set_status(self.thread, "active")
        prompt = self.hook("UserPromptSubmit", prompt=text)
        if prompt.context:
            self.print("Prompt context: %s\n" % prompt.context)
        if prompt.refusal:
            self.print("Prompt refused: %s\n" % prompt.refusal)
            self.server.set_status(self.thread, "idle")
            return
        with self.server.lock:
            self.thread["preview"] = self.thread["preview"] or text
            self.thread["turns"].append({"id": self.turn, "status": "inProgress", "items": [], "itemsView": "full",
                                         "error": None, "startedAt": int(time.time()), "completedAt": None})
            self.server.keep(self.thread)
        self.steers_into = self.turn
        self.note("userMessage", content=[{"type": "text", "text": text, "text_elements": []}])
        self.title()
        self.answer(text, word, rest)

    def answer(self, text, word, rest):
        """The turn itself, after its hooks: what the fake's own lines ask for."""
        if text == "compact":
            self.context_tokens = COMPACTED_TOKENS
            self.write_context()
            self.end_turn("completed")
            self.server.set_status(self.thread, "idle")
            self.print("Compacted.\n")
        elif text == "work":
            self.say("Working.\n")
            message = self.wait_for("done")
            self.finish("Done." if message is None else "Heard: " + message)
        elif text == "fail":
            self.fail(HIGH_DEMAND)
        elif text == "limit":
            self.server.is_limited = True
            self.fail(USAGE_LIMIT)
        elif word == "run" and rest:
            self.finish(self.commands([rest], self.thread) or "Ran %s." % rest)
        elif word == "patch" and rest:
            self.finish(self.patch(rest))
        elif word == "edit" and rest:
            self.finish(self.patch(rest, asks=True))
        elif word == "question" and rest:
            self.finish(self.question(rest))
        elif word == "aside" and rest:
            self.aside(rest)
        elif word == "plan" and rest:
            self.mode = "plan"
            self.print("Plan: %s\n" % rest)
            self.note("plan", text=rest)
            self.finish("Looked around.")
            with self.changed:
                self.questions = [asked for asked in self.questions if asked.request is not None]
            self.show_question(PLAN_QUESTION)
        elif word == "child" and rest:
            command, _, then = rest.partition(" then ")
            text = self.subagent(command)
            if then == "work":
                self.say(text + "\nWorking.\n")
                message = self.wait_for("done")
                text = "Done." if message is None else "Heard: " + message
            self.finish(text)
        else:
            self.finish("Fake codex: " + text)

    def title(self):
        """The hidden thread codex opens on the first prompt to name the session."""
        if self.is_titled:
            return
        self.is_titled = True
        hidden = self.server.new_thread(self.cwd, ephemeral=True, threadSource="thread_title")
        self.server.broadcast("thread/started", {"thread": hidden})
        for kind in ("active", "idle", "notLoaded"):
            self.server.set_status(hidden, kind)
        self.server.broadcast("thread/closed", {"threadId": hidden["id"]})

    def finish(self, text):
        is_again = False
        while True:
            self.say(text + "\n")
            self.note("agentMessage", text=text, phase="final_answer")
            self.requested(REQUEST_TOKENS)
            reason = self.hook("Stop", stop_hook_active=is_again, last_assistant_message=text).refusal
            if not reason:
                break
            text, is_again = "Fake codex: " + reason, True
        self.end_turn("completed")
        self.server.set_status(self.thread, "idle")

    def requested(self, tokens):
        """Tells of a request to the model that took `tokens` more of the context."""
        self.context_tokens += tokens
        self.hook("PostModelRequest", kind="sampling", request_id=str(uuid.uuid4()), attempt_number=1,
                  thread_id=self.thread["id"], status="completed", error=None, response_id="r1",
                  token_usage={"input_tokens": self.context_tokens - 100, "cached_input_tokens": 0,
                               "cache_write_input_tokens": 0, "output_tokens": 100, "reasoning_output_tokens": 0,
                               "total_tokens": self.context_tokens})
        self.write_context()

    def write_context(self):
        """Writes what Codex does after a request: the last one beside the sum of the session's."""
        path = self.thread["path"]
        if not os.path.exists(path):
            return
        event = {"type": "token_count", "info": {"total_token_usage": {"total_tokens": 10 * self.context_tokens},
                                                 "last_token_usage": {"total_tokens": self.context_tokens},
                                                 "model_context_window": CONTEXT_WINDOW}}
        with open(path, "a", encoding="utf-8") as file:
            file.write(compact({"timestamp": "", "type": "event_msg", "payload": event}) + "\n")

    def fail(self, error):
        self.hook("PostModelRequest", kind="sampling", request_id=str(uuid.uuid4()), attempt_number=1,
                  thread_id=self.thread["id"], status="failed", error=error, token_usage=None, response_id=None)
        self.end_turn("failed", error)
        self.server.set_status(self.thread, "systemError")
        self.print("Failed.\n")

    def interrupt(self):
        self.hook("Interrupt")
        if self.thread["turns"]:
            self.end_turn("interrupted")
        with self.changed:
            self.is_queue_held = True
        self.server.set_status(self.thread, "idle")
        self.say("Interrupted.\n")

    def commands(self, commands, thread):
        """Asks for the commands in the thread, all at once; the text that ends the turn when one is refused."""
        child = thread if thread is self.child else None
        uses, asked = [], []
        for command in commands:
            use, given = "exec-" + str(uuid.uuid4()), {"command": command}
            refusal = self.hook("PreToolUse", ("Bash",), child, tool_name="Bash", tool_input=given,
                                tool_use_id=use).refusal
            if refusal:
                return "Command refused: " + refusal
            wider = dict(given, description="Do you want to allow this command?",
                         sandbox_permissions="require_escalated")
            permission = self.hook("PermissionRequest", ("Bash",), child, tool_name="Bash", tool_input=wider)
            if permission.refusal:
                return "Command refused: " + permission.refusal
            uses.append(use)
            if not permission.is_allowed:
                asked.append((command, use))
        if asked:
            self.server.set_status(thread, "active", ["waitingOnApproval"])
            requests = [self.ask(command, thread, use) for command, use in asked]
            if child is None or self.is_child_heard:
                for (command, _), request in zip(asked, requests):
                    self.show_question("Allow %s?" % command, request, child is not None)
            results = self.results(requests, {"decision": "accept"})
            self.server.set_status(thread, "active")
            for (command, _), result in zip(asked, results):
                decision = result.get("decision")
                if isinstance(decision, dict):
                    self.print("Rule kept: %s\n" % compact(decision))
                elif decision not in ("accept", "acceptForSession"):
                    return "Command declined: " + command
        for command, use in zip(commands, uses):
            self.hook("PostToolUse", ("Bash",), child, tool_name="Bash", tool_input={"command": command},
                      tool_response="", tool_use_id=use)
            if not child:
                self.note("commandExecution", command="/bin/zsh -lc " + shlex.quote(command), cwd=self.cwd,
                          status="completed", aggregatedOutput="", exitCode=0,
                          commandActions=[{"type": "unknown", "command": command}])
        return None

    def ask(self, command, thread, use):
        rule = shlex.split(command)[:1]
        return self.server.request(self, thread, "item/commandExecution/requestApproval", {
            "kind": "command", "itemId": use, "startedAtMs": int(time.time() * 1000), "environmentId": "local",
            "reason": "Do you want to allow this command?", "command": "/bin/zsh -lc " + shlex.quote(command),
            "cwd": self.cwd, "commandActions": [{"type": "unknown", "command": command}],
            "proposedExecpolicyAmendment": rule, "availableDecisions": [
                "accept", {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": rule}}, "cancel"]})

    def question(self, rest):
        questions = []
        for number, text in enumerate(rest.split(";")):
            asked, _, options = text.partition("=")
            questions.append({"id": "q%d" % number, "header": "Question", "question": asked.strip(), "isOther": True,
                              "isSecret": False, "options": [{"label": label.strip(), "description": ""}
                                                             for label in options.split("|")]})
        use = "call_" + uuid.uuid4().hex
        self.server.set_status(self.thread, "active", ["waitingOnUserInput"])
        request = self.server.request(self, self.thread, "item/tool/requestUserInput", {
            "itemId": use, "questions": questions, "isBlocking": True, "autoResolutionMs": None})
        self.show_question("Question: " + " / ".join(question["question"] for question in questions), request)
        first = {question["id"]: {"answers": [question["options"][0]["label"]]} for question in questions}
        result = self.results([request], {"answers": first})[0]
        self.server.set_status(self.thread, "active")
        return "Answers: " + " / ".join(", ".join(result["answers"][question["id"]]["answers"])
                                        for question in questions)

    def aside(self, rest):
        works, asked = rest.startswith("working "), rest.replace("working ", "", 1)
        question, _, options = asked.partition("=")
        given = {"title": question.strip()}
        if options:
            given["options"] = [label.strip() for label in options.split("|")]
        tool = "request_user_input_async"
        fields = {"tool_name": tool, "tool_input": {"questions": [given]}, "tool_use_id": "call_" + uuid.uuid4().hex}
        self.hook("PreToolUse", (tool,), **fields)
        self.print("? %s\n" % given["title"])
        self.hook("PostToolUse", (tool,), tool_response='{"accepted":true}', **fields)
        message = self.wait_for("done") if works else None
        self.finish("Asked." if message is None else "Heard: " + message)

    def patch(self, rest, asks=False):
        try:
            paths = shlex.split(rest)
        except ValueError:
            paths = rest.split()
        text, changed, changes = "*** Begin Patch\n", "", []
        for path in paths:
            exists = os.path.exists(os.path.join(self.cwd, path))
            changes.append({"path": os.path.join(self.cwd, path),
                            "kind": {"type": "update", "move_path": None} if exists else {"type": "add"},
                            "diff": "@@ -1 +1 @@\n-old\n+new\n" if exists else "new\n"})
            if os.path.exists(os.path.join(self.cwd, path)):
                text += "*** Update File: %s\n@@\n-old\n+new\n" % path
                changed += "M %s\n" % path
            else:
                text += "*** Add File: %s\n+new\n" % path
                changed += "A %s\n" % path
        fields = {"tool_name": "apply_patch", "tool_input": {"command": text + "*** End Patch"},
                  "tool_use_id": "exec-" + str(uuid.uuid4()), "tool_target_is_remote": False}
        names = ("apply_patch", "Edit", "Write")
        refusal = self.hook("PreToolUse", names, **fields).refusal
        if refusal:
            return "Edit refused: " + refusal
        if asks and not self.allows(changes, paths):
            return "Edit declined."
        self.hook("PostToolUse", names, tool_response="Exit code: 0\nWall time: 0.0 seconds\nOutput:\nSuccess. "
                  "Updated the following files:\n" + changed, **fields)
        return "Edit allowed."

    def allows(self, changes, paths):
        self.hook("PermissionRequest", ("apply_patch", "Edit", "Write"), tool_name="apply_patch", tool_input={})
        item = {"type": "fileChange", "id": "exec-" + str(uuid.uuid4()), "changes": changes, "status": "inProgress"}
        self.unfinished = [item]
        now = int(time.time() * 1000)
        self.server.tell_subscribers(self.thread, {"method": "item/started", "params": {
            "item": item, "threadId": self.thread["id"], "turnId": self.turn, "startedAtMs": now}})
        self.server.set_status(self.thread, "active", ["waitingOnApproval"])
        request = self.server.request(self, self.thread, "item/fileChange/requestApproval", {
            "itemId": item["id"], "startedAtMs": now, "reason": None, "grantRoot": None})
        self.show_question("Allow edits of %s?" % ", ".join(paths), request)
        try:
            result = self.results([request], {"decision": "accept"})[0]
        finally:
            self.unfinished = []
        self.server.set_status(self.thread, "active")
        return result.get("decision") == "accept"

    def subagent(self, command):
        self.is_child_heard = True
        self.child = child = self.server.new_thread(self.cwd, parentThreadId=self.thread["id"],
                                                    sessionId=self.thread["id"], threadSource="subagent")
        self.server.set_status(child, "idle")
        self.server.set_status(child, "active")
        self.hook("SubagentStart", ("worker",), child)
        if command.startswith("once "):
            _, gate, command = command.split(" ", 2)
            while not os.path.exists(os.path.join(self.cwd, gate)):
                time.sleep(0.05)
        commands = [part.strip() for part in command.split(" & ")]
        try:
            text = self.commands(commands, child) or "Child ran %s." % ", ".join(commands)
        except Interrupted:
            # Codex runs no hook for it, and the turn of the parent goes on.
            self.end_child()
            return "Child interrupted."
        self.hook("SubagentStop", ("worker",), child, transcript_path=self.transcript(self.thread),
                  agent_transcript_path=self.transcript(child), stop_hook_active=False, last_assistant_message=text)
        self.end_child()
        return text

    def end_child(self):
        child, self.child = self.child, None
        self.server.set_status(child, "idle")
        self.server.set_status(child, "notLoaded")


def serve_stdio(server):
    def send(message):
        sys.stdout.buffer.write((compact(message) + "\n").encode("utf-8", "surrogateescape"))
        sys.stdout.buffer.flush()

    client = Client(send)
    for line in iter(sys.stdin.buffer.readline, b""):
        server.handle(client, line.decode("utf-8", "replace"))


def serve_socket(server, path):
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        listener.connect(path)
        fail("%s is in use" % path)
    except OSError:
        listener.close()
    try:
        if os.path.exists(path):
            os.unlink(path)
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        listener.bind(path)
        listener.listen(16)
    except OSError as error:
        fail("cannot listen on %s: %s" % (path, error))

    def stop(*_):
        try:
            os.unlink(path)
        except OSError:
            pass
        server.end(0)

    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, stop)

    def serve(connection):
        channel = Channel(connection, is_client=False)
        client = Client(channel.send)
        try:
            channel.upgrade()
            for text in iter(channel.receive, None):
                server.handle(client, text)
        except OSError:
            pass
        server.left(client)
        channel.outgoing.put((8, b""))

    while True:
        connection, _ = listener.accept()
        threading.Thread(target=serve, args=(connection,), daemon=True).start()


class Remote:
    """A connection to the server for the window and `queue`."""

    def __init__(self, address, name):
        path = address[len("unix://"):] if address.startswith("unix://") else address
        connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            connection.connect(path)
            connection.sendall(("GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                                "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: %s\r\n\r\n"
                                % base64.b64encode(os.urandom(16)).decode()).encode())
            self.channel = Channel(connection, is_client=True)
            self.channel.upgrade()
        except OSError as error:
            fail("cannot connect to %s: %s" % (path, error))
        self.last = 0
        self.waiting = collections.deque()
        self.call("initialize", {"clientInfo": {"name": name, "version": "0.180.0"}})
        self.channel.send({"method": "initialized"})

    def request(self, method, params):
        self.last += 1
        self.channel.send({"id": self.last, "method": method, "params": params})

    def call(self, method, params):
        self.request(method, params)
        while True:
            text = self.channel.receive()
            if text is None:
                fail("the server went away")
            message = json.loads(text)
            if message.get("id") == self.last and "method" not in message:
                if "error" in message:
                    fail(message["error"]["message"])
                return message["result"]
            self.waiting.append(message)

    def messages(self):
        while self.waiting:
            yield self.waiting.popleft()
        for text in iter(self.channel.receive, None):
            yield json.loads(text)


def show(text):
    sys.stdout.buffer.write(text.encode("utf-8", "surrogateescape"))
    sys.stdout.buffer.flush()


def take_terminal():
    """Codex sets the terminal up for itself, whatever the tab left it in; this window reads lines."""
    if not sys.stdin.isatty():
        return
    modes = termios.tcgetattr(sys.stdin)
    modes[0] |= termios.ICRNL
    modes[3] |= termios.ICANON | termios.ECHO | termios.ISIG | termios.IEXTEN
    termios.tcsetattr(sys.stdin, termios.TCSANOW, modes)


def run_window(options, words):
    cwd = os.path.realpath(options.get("-C") or options.get("--cd") or os.getcwd())
    opening = {"cwd": cwd}
    if words and words[0] in ("resume", "fork"):
        if len(words) < 2:
            fail("%s needs a session id" % words[0])
        opening[words[0]] = words[1]
        words = words[2:]
    take_terminal()
    remote = Remote(options["--remote"], "codex-tui")
    state = {"is_connected": True, "is_leaving": False}

    def banner(thread):
        show("Fake codex\n%s\n" % thread)

    def listen():
        try:
            for message in remote.messages():
                method, params = message.get("method"), message.get("params") or {}
                if method == "fake/print":
                    show(params["text"])
                elif method == "fake/thread":
                    banner(params["threadId"])
                elif method == "fake/exit":
                    os._exit(0)
            state["is_connected"] = False
            if state["is_leaving"]:
                os._exit(0)
            show("\nConnection lost.\n" + PROMPT)
        except OSError:
            os._exit(0)

    def send(text):
        remote.request("fake/line", {"text": text})

    opened = remote.call("fake/open", opening)
    banner(opened["thread"]["id"])
    if not opened["isShownAgain"]:
        show(PROMPT)
    if words:
        show(words[0] + "\n")
        send(words[0])
    threading.Thread(target=listen, daemon=True).start()
    while True:
        try:
            line = sys.stdin.buffer.readline()
        except OSError:
            line = b""
        if not line:
            os._exit(0)
        text = line.decode("utf-8", "replace").rstrip("\r\n")
        state["is_leaving"] = state["is_leaving"] or text == "/exit"
        if state["is_connected"]:
            send(text)
        elif state["is_leaving"]:
            os._exit(0)
        else:
            show(PROMPT)


def login_file():
    beside_the_home = os.path.expanduser("~/fake-login.json")
    if os.path.exists(beside_the_home):
        return beside_the_home
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    return os.path.join(home, "fake-login.json")


def read_login():
    try:
        with open(login_file()) as file:
            return json.load(file)
    except OSError:
        return {}


def keep_login(login):
    with open(login_file(), "w") as file:
        json.dump(login, file)


def account():
    """Who is signed in: as `fake-login.json` tells, else a ChatGPT account unless the environment says no one."""
    if os.path.exists(login_file()):
        return read_login().get("account")
    return None if os.environ.get("FAKE_CODEX_SIGNED_OUT") else {"type": "chatgpt"}


def run_login(arguments):
    say = lambda text: print(text, file=sys.stderr, flush=True)
    home = os.environ.get("CODEX_HOME")
    if home and not os.path.isdir(home):
        say('Error loading configuration: CODEX_HOME points to "%s", but that path does not exist' % home)
        sys.exit(1)
    if arguments == ["status"]:
        kind = (account() or {}).get("type")
        say({None: "Not logged in", "apiKey": "API key configured - sk-***"}.get(kind, "Logged in using ChatGPT"))
        sys.exit(0 if kind else 1)
    if arguments == ["--with-api-key"]:
        if not sys.stdin.read().strip():
            say("No API key provided via stdin.")
            sys.exit(1)
        keep_login({"account": {"type": "apiKey"}})
        say("API key saved.")
        return
    if arguments != ["--device-auth"]:
        fail("fake codex signs in only with --device-auth or --with-api-key")
    if read_login().get("refused"):
        say("Error logging in: device code request failed with status 403 Forbidden")
        sys.exit(1)
    print("\nWelcome to Codex [v\033[90m0.180.0\033[0m]\n\nFollow these steps to sign in with ChatGPT using device code "
          "authorization:\n\n1. Open this link in your browser and sign in to your account\n"
          "   \033[94mhttps://auth.openai.com/codex/device\033[0m\n\n"
          "2. Enter this one-time code \033[90m(expires in 15 minutes)\033[0m\n   \033[94mFAKE-C0DE1\033[0m\n", flush=True)
    while not read_login().get("entered"):
        time.sleep(0.2)
    keep_login({"account": {"type": "chatgpt", "email": "sam@example.com", "planType": "plus"}})
    say("Successfully logged in")


def run_queue(options):
    for flag in ("--remote", "--thread", "--message"):
        if flag not in options:
            fail("queue needs %s" % flag)
    result = Remote(options["--remote"], "codex-queue").call(
        "fake/queue", {"threadId": options["--thread"], "text": options["--message"]})
    print("Queued message %s for thread %s." % (result["id"], options["--thread"]))


def refused_by_hooks(settings, command):
    call = json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": command}})
    hooks = [hook for hook in read_hooks(settings) if hook.event == "PreToolUse" and hook.trust == "trusted"]
    return any(subprocess.run(["/bin/sh", "-c", hook.command], input=call.encode(), stderr=subprocess.DEVNULL)
               .returncode for hook in hooks)


def call_server(program, tool, arguments):
    server = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(number, method, params):
        server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
        server.stdin.flush()
        return server.stdout.readline()

    ask(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                          "clientInfo": {"name": "codex", "version": "0.180.0"}})
    ask(2, "tools/call", {"name": tool, "arguments": arguments})
    server.stdin.close()
    server.wait(10)


def run_exec(settings, options, words):
    """One answer without a terminal, as `codex exec --json` prints it."""
    question = sys.stdin.read()
    record = os.environ.get("FAKE_CODEX_RECORD")
    if record:
        with open(os.path.join(record, "args"), "w") as file:
            file.write("\n".join(sys.argv[1:]) + "\n")
        with open(os.path.join(record, "stdin"), "w") as file:
            file.write(question)
    if account() is None:
        print("Error: Not logged in. Run `codex login` or set CODEX_API_KEY.", file=sys.stderr)
        sys.exit(1)
    resumed = words[2] if words[1:2] == ["resume"] else None

    def say(kind, **rest):
        print(json.dumps(dict(type=kind, **rest)), flush=True)

    say("thread.started", thread_id=resumed or str(uuid.uuid4()))
    say("turn.started")
    say("item.completed", item={"id": "item_0", "type": "agent_message", "text": "I'll look.", "phase": "commentary"})
    commands = [line[4:] for line in question.splitlines() if line.startswith("try ")] or ["cat app.py"]
    for index, text in enumerate(commands):
        if refused_by_hooks(settings, text):
            say("item.completed", item={"id": "try_%d" % index, "type": "tool_call", "tool": "exec_command"})
            continue
        command = {"id": "try_%d" % index, "type": "command_execution", "command": "/bin/zsh -lc '%s'" % text}
        say("item.started", item=dict(command, status="in_progress"))
        say("item.completed", item=dict(command, status="completed", exit_code=0))
    for line in question.splitlines():
        if line.startswith("mcp "):
            tool, _, given = line[4:].partition(" ")
            call = {"id": "mcp", "type": "mcp_tool_call", "server": "drakkar", "tool": tool}
            say("item.started", item=dict(call, status="in_progress"))
            call_server(settings["mcp_servers.drakkar"]["command"], tool, json.loads(given or "{}"))
            say("item.completed", item=dict(call, status="completed"))
    answer = os.environ.get("FAKE_CODEX_TEXT") or "Fake codex: " + question.strip().splitlines()[-1]
    say("item.completed", item={"id": "item_2", "type": "agent_message", "text": answer, "phase": "final_answer"})
    say("turn.completed", usage={"input_tokens": 3, "cached_input_tokens": 0, "output_tokens": 2})


def main(server_type=Server, window=run_window):
    arguments = sys.argv[1:]
    if arguments[:1] in (["--version"], ["-V"]):
        version = os.environ.get("FAKE_CODEX_VERSION", "0.180.0")
        if not version:
            sys.exit(1)
        print("codex-cli " + version)
        return
    if arguments[:1] == ["login"]:
        run_login(arguments[1:])
        return
    if arguments == ["logout"]:
        keep_login({})
        print("Successfully logged out", file=sys.stderr)
        return
    settings, options, words = {}, {}, []
    while arguments:
        argument = arguments.pop(0)
        if argument == "--":
            words += arguments
            break
        flag, equals, value = argument.partition("=")
        if argument.startswith("--") and equals:
            pass
        elif argument in VALUE_FLAGS:
            if not arguments:
                fail("a value is required for '%s'" % argument)
            flag, value = argument, arguments.pop(0)
        elif argument.startswith("-") and argument != "-":
            continue
        else:
            words.append(argument)
            continue
        if flag in ("-c", "--config"):
            key, _, value = value.partition("=")
            settings[key.strip()] = toml(value.strip())
        else:
            options[flag] = value

    if words[:1] == ["app-server"]:
        server = server_type(settings)
        listen = options.get("--listen", "stdio://")
        if listen.startswith("unix://"):
            serve_socket(server, listen[len("unix://"):])
        serve_stdio(server)
    elif words[:1] == ["queue"]:
        run_queue(options)
    elif words[:1] == ["sandbox"]:
        if options.get("--permission-profile") not in settings.get("permissions", {}):
            fail("no such permission profile")
    elif words[:1] == ["exec"]:
        run_exec(settings, options, words)
    elif "--remote" in options:
        window(options, words)
    else:
        fail("fake codex has no window without --remote")


if __name__ == "__main__":
    if signal.getsignal(signal.SIGINT) != signal.SIG_IGN:
        signal.signal(signal.SIGINT, signal.SIG_DFL)
    main()
