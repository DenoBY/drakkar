#!/usr/bin/env python3
"""Converts Drakkar's data folder, as the build of main before remote mode wrote it, to the formats remote mode reads.

Run it once, with Drakkar quit:

    /usr/bin/python3 Scripts/migrate_data_to_remote_mode.py [data folder]

The data folder defaults to ~/Library/Application Support/Drakkar. Before it changes anything it copies the whole folder
next to it, as "<folder> backup before remote-mode <time>"; it never removes or overwrites a backup. What it converts:

- state.json of format 3 (or older) becomes format 4: each project gets the id Drakkar gives a project first opened at
  its root.
- backlog/<hash>.json of version 1 becomes version 2: the backlog as a new replica of this machine, its tasks in their
  order, its next number kept.

Everything else main wrote is already in the format remote mode reads. Data already converted is left as it is, so a
second run changes nothing. The script also takes the data folder of a server's drakkar-host (~/.drakkar-host/state),
whose backlog/ may hold files of version 1, with drakkar-host stopped.

--dry-run prints what would be converted and changes nothing.

Only the standard library of the Python that comes with Xcode (3.9) is used.
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import uuid

STATE_FORMAT = 4
BACKLOG_VERSION = 2
# The programs that write the folder: the app, its background program, and a server's host.
PROCESS_NAMES = ["Drakkar", "drakkar-host"]
# Tests name processes of their own here; a user never sets it.
PROCESS_NAMES_VARIABLE = "MIGRATE_DRAKKAR_PROCESSES"

BACKLOG_FILE = re.compile(r"^[0-9a-f]{16}\.json$")
UUID_TEXT = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")


class Refusal(Exception):
    """Why the script stops before changing anything."""


# MARK: - JSON as Drakkar reads and writes it


def read_json(path):
    with open(path, "rb") as file:
        return json.loads(file.read().decode("utf-8"))


def json_text(value):
    """The JSON the app writes: pretty, keys sorted, slashes as they are."""
    return json.dumps(value, indent=2, sort_keys=True, ensure_ascii=False, separators=(",", " : ")) + "\n"


def write_in_place(path, text):
    """Replaces `path` in one step, with the file's permissions: a crash leaves the old file or the new one."""
    mode = os.stat(path).st_mode & 0o7777
    folder = os.path.dirname(path)
    descriptor, temporary = tempfile.mkstemp(prefix=".migrate-", suffix=".tmp", dir=folder)
    try:
        with os.fdopen(descriptor, "wb") as file:
            file.write(text.encode("utf-8"))
            file.flush()
            os.fsync(file.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    except BaseException:
        if os.path.exists(temporary):
            os.unlink(temporary)
        raise


def is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def as_value(value):
    """A value as the app's JSONValue writes it: a whole number without a fraction."""
    if isinstance(value, float) and value.is_integer() and abs(value) < 9e15:
        return int(value)
    if isinstance(value, list):
        return [as_value(item) for item in value]
    if isinstance(value, dict):
        return {key: as_value(item) for key, item in value.items()}
    return value


def uuid_value(value):
    """A UUID as Swift's `UUID` reads and writes it (upper case); `None` for one it does not read."""
    if isinstance(value, str) and UUID_TEXT.match(value):
        return value.upper()
    return None


# MARK: - state.json: format 3 → 4


def project_id(root):
    """The id Drakkar gives a project first opened at `root` (`ProjectID(firstOpenedAt:)`); `None` for no URL."""
    if not isinstance(root, str):
        return None
    # `root.path(percentEncoded: false)`: the URL's path, decoded, a trailing slash kept.
    path = urllib.parse.unquote(urllib.parse.urlsplit(root).path, encoding="utf-8", errors="strict")
    digest = bytearray(hashlib.sha256(("drakkar-project:" + path).encode("utf-8")).digest()[:16])
    # Version 8 (custom) and the RFC 4122 variant, as Drakkar sets them.
    digest[6] = (digest[6] & 0x0F) | 0x80
    digest[8] = (digest[8] & 0x3F) | 0x80
    return str(uuid.UUID(bytes=bytes(digest))).upper()


def plan_state(folder, plan, notes):
    path = os.path.join(folder, "state.json")
    if not os.path.isfile(path):
        return
    try:
        state = read_json(path)
    except (ValueError, UnicodeDecodeError) as error:
        notes.append("state.json does not read ({}): left as it is; Drakkar sets it aside.".format(error))
        return
    version = state.get("version") if isinstance(state, dict) else None
    if not is_int(version):
        notes.append("state.json has no format: left as it is; Drakkar sets it aside.")
        return
    if version == STATE_FORMAT:
        return
    if version > STATE_FORMAT:
        notes.append("state.json is of format {}, newer than this script knows: left as it is.".format(version))
        return
    plan.append(("state.json", "format {} → {}".format(version, STATE_FORMAT), lambda: convert_state(path)))


def convert_state(path):
    state = read_json(path)
    projects = state.get("projects")
    if isinstance(projects, list):
        for project in projects:
            # A project without a root does not read in any build; it keeps what it has.
            if not isinstance(project, dict) or uuid_value(project.get("id")) is not None:
                continue
            identifier = project_id(project.get("root"))
            if identifier is not None:
                project["id"] = identifier
    state["version"] = STATE_FORMAT
    write_in_place(path, json_text(state))


# MARK: - backlog/<hash>.json: version 1 → 2


def decode_workspace(value):
    if not isinstance(value, dict) or not isinstance(value.get("path"), str):
        return None
    workspace = {"path": value["path"]}
    branch = value.get("branch")
    if branch is not None:
        if not isinstance(branch, str):
            return None
        workspace["branch"] = branch
    return workspace


def decode_link(value):
    """A `BacklogLink` as the app reads it, written as it writes it; `None` for one it does not read."""
    if not isinstance(value, dict) or len(value) != 1:
        return None
    (case, payload), = value.items()
    if not isinstance(payload, dict):
        return None
    if case == "workspace":
        workspace = decode_workspace(payload.get("_0"))
        return None if workspace is None else {"workspace": {"_0": workspace}}
    if case == "mainSession":
        pane = uuid_value(payload.get("paneID"))
        session = payload.get("sessionID")
        if pane is None or (session is not None and not isinstance(session, str)):
            return None
        link = {"paneID": pane}
        if session is not None:
            link["sessionID"] = session
        return {"mainSession": link}
    return None


def decode_deletion(value):
    if not isinstance(value, dict):
        return None
    batch = uuid_value(value.get("batch"))
    workspace = decode_workspace(value.get("workspace"))
    if batch is None or workspace is None:
        return None
    return {"batch": batch, "workspace": workspace}


def decode_task(value):
    """A `BacklogTask` as the app reads it, written as it writes it; `None` for one it does not read."""
    if not isinstance(value, dict):
        return None
    number, title, status, created = (value.get(key) for key in ("number", "title", "status", "createdAt"))
    if not is_int(number) or not isinstance(title, str) or not is_number(created):
        return None
    if status not in ("todo", "inProgress", "done"):
        return None
    task = {"number": number, "title": title, "status": status, "createdAt": created}
    body = value.get("body")
    projects = value.get("projects")
    if body is not None and not isinstance(body, str):
        return None
    if projects is not None and not (isinstance(projects, list) and all(isinstance(p, str) for p in projects)):
        return None
    task["body"] = body if body is not None else ""
    task["projects"] = projects if projects is not None else []
    for key, check in (("doneAt", is_number), ("commit", lambda v: isinstance(v, str))):
        if value.get(key) is not None:
            if not check(value[key]):
                return None
            task[key] = value[key]
    # A label, link or deletion the app cannot read costs only itself, not the task.
    if value.get("label") in ("bug", "feature", "idea", "chore"):
        task["label"] = value["label"]
    for key, decode in (("link", decode_link), ("deletion", decode_deletion)):
        if value.get(key) is not None:
            decoded = decode(value[key])
            if decoded is not None:
                task[key] = decoded
    return task


class Replica:
    """`Replica` with its `HybridClock`: records of fields, each with the time of its write."""

    def __init__(self, node):
        self.node = node
        self.millis = 0
        self.counter = 0
        self.records = {}
        self.latest = None

    def write(self, value, field, record, now):
        if now > self.millis:
            self.millis = now
            self.counter = 0
        else:
            self.counter += 1
        time = {"counter": self.counter, "millis": self.millis, "node": self.node}
        self.records.setdefault(record, {})[field] = {"time": time, "value": as_value(value)}
        self.latest = time

    def encoded(self):
        return {
            "clock": {"counter": self.counter, "millis": self.millis, "node": self.node},
            "position": {"latest": {} if self.latest is None else {self.node: dict(self.latest)}},
            "records": self.records,
        }


def backlog_replica(tasks, next_number, now):
    """`BacklogReplica(id:holding:now:)`: a new replica holding the backlog as its own writes."""
    replica = Replica(str(uuid.uuid4()).lower())
    for index, task in enumerate(tasks):
        record = str(uuid.uuid4()).lower()
        state = {key: task[key] for key in ("status", "doneAt", "link", "commit", "deletion") if key in task}
        fields = {
            "number": task["number"],
            "title": task["title"],
            "body": task["body"],
            "label": task.get("label"),
            "projects": task["projects"],
            "createdAt": task["createdAt"],
            "state": state,
        }
        for field in sorted(fields):
            replica.write(fields[field], field, record, now)
        replica.write(index, "order", record, now)
    # `Backlog(tasks:nextNumber:)`: never a number a task has, never below 1.
    next_number = max(next_number, max((task["number"] for task in tasks), default=0) + 1, 1)
    if tasks or next_number != 1:
        replica.write(next_number, "nextNumber." + replica.node, "", now)
    return replica


def read_backlog_v1(path):
    """The root, tasks and next number of a backlog of version 1; `None` for a file the app sets aside."""
    try:
        content = read_json(path)
    except (ValueError, UnicodeDecodeError):
        return None
    if not isinstance(content, dict) or not isinstance(content.get("tasks"), list):
        return None
    root = content.get("root")
    next_number = content.get("nextNumber")
    if (root is not None and not isinstance(root, str)) or (next_number is not None and not is_int(next_number)):
        return None
    tasks = [task for task in (decode_task(value) for value in content["tasks"]) if task is not None]
    return (root or "", tasks, next_number if next_number is not None else 1)


def plan_backlogs(folder, plan, notes):
    backlogs = os.path.join(folder, "backlog")
    if not os.path.isdir(backlogs):
        return
    for name in sorted(os.listdir(backlogs)):
        path = os.path.join(backlogs, name)
        if not os.path.isfile(path):
            continue
        if not BACKLOG_FILE.match(name):
            if re.match(r"^[0-9a-f]{16}\.v\d+\.json$", name):
                notes.append("backlog/{}: the copy an earlier remote-mode build kept; unused, yours to delete.".format(name))
            continue
        try:
            content = read_json(path)
        except (ValueError, UnicodeDecodeError):
            content = None
        version = content.get("version") if isinstance(content, dict) else None
        if version == BACKLOG_VERSION:
            continue
        if is_int(version) and version != 1:
            notes.append("backlog/{} is of version {}: left as it is.".format(name, version))
            continue
        if version is None or read_backlog_v1(path) is None:
            notes.append("backlog/{} does not read: left as it is; Drakkar sets it aside.".format(name))
            continue
        plan.append(("backlog/" + name, "version 1 → 2", lambda path=path: convert_backlog(path)))


def convert_backlog(path):
    root, tasks, next_number = read_backlog_v1(path)
    now = int(time.time() * 1000)
    replica = backlog_replica(tasks, next_number, now)
    content = {"version": BACKLOG_VERSION, "root": root, "replica": {"replica": replica.encoded()}}
    write_in_place(path, json_text(content))


# MARK: - Leftovers of earlier remote-mode builds


def note_leftovers(folder, notes):
    if os.path.isfile(os.path.join(folder, "machines.v1.json")):
        notes.append("machines.v1.json: the copy an earlier remote-mode build kept; unused, yours to delete.")
    parent, name = os.path.split(os.path.normpath(folder))
    old = os.path.join(parent, name + " backup before format 4")
    if os.path.isdir(old):
        notes.append('"{}": the copy an earlier remote-mode build made; unused, yours to delete.'.format(old))


# MARK: - Checks and the backup


def running_programs():
    names = os.environ.get(PROCESS_NAMES_VARIABLE)
    names = [name for name in names.split(",") if name] if names is not None else PROCESS_NAMES
    # ps rather than pgrep: pgrep does not list every process a sandboxed shell can see.
    listing = subprocess.run(["ps", "-A", "-o", "ucomm="], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if listing.returncode != 0:
        raise Refusal("The running programs could not be listed: {}".format(listing.stderr.strip()))
    commands = {line.strip() for line in listing.stdout.splitlines()}
    return [name for name in names if name in commands]


def regular_files(folder):
    """Each regular file under `folder` with its size, by its path inside it."""
    files = {}
    for root, directories, names in os.walk(folder):
        for name in names:
            path = os.path.join(root, name)
            if os.path.isfile(path) and not os.path.islink(path):
                files[os.path.relpath(path, folder)] = os.path.getsize(path)
    return files


def make_backup(folder):
    """Copies the whole folder next to it; refuses when the copy is not whole."""
    parent, name = os.path.split(os.path.normpath(folder))
    stamp = datetime.datetime.now().strftime("%Y-%m-%d %H.%M.%S")
    backup = os.path.join(parent, "{} backup before remote-mode {}".format(name, stamp))
    if os.path.lexists(backup):
        raise Refusal('"{}" already exists; run again in a second.'.format(backup))
    # Copied under a name of its own, renamed once whole: a copy cut short is never taken for one.
    partial = os.path.join(parent, ".{}.partial-{}".format(os.path.basename(backup), os.getpid()))
    # -p keeps modes, owners, times, flags, ACLs and extended attributes (cp -a on Linux); sockets of a Drakkar that
    # ran are left out, as nothing is in them.
    flags = "-Rp" if sys.platform == "darwin" else "-a"
    copy = subprocess.run(["cp", flags, folder, partial], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        if copy.returncode != 0:
            raise Refusal("The backup could not be made: {}".format(copy.stderr.strip() or "cp failed"))
        if regular_files(partial) != regular_files(folder):
            raise Refusal("The backup is not whole: its files differ from the data folder's.")
        os.rename(partial, backup)
    except BaseException:
        shutil.rmtree(partial, ignore_errors=True)
        raise
    return backup


def default_folder():
    return os.path.expanduser("~/Library/Application Support/Drakkar")


def quoted(path):
    return "'" + path.replace("'", "'\\''") + "'"


def main(arguments):
    parser = argparse.ArgumentParser(description="Converts Drakkar's data folder to the formats remote mode reads.")
    parser.add_argument("folder", nargs="?", default=default_folder(), help="the data folder (default: %(default)s)")
    parser.add_argument("--dry-run", action="store_true", help="print what would be converted, change nothing")
    options = parser.parse_args(arguments)
    folder = os.path.abspath(os.path.expanduser(options.folder))
    try:
        if not os.path.isdir(folder) or os.path.islink(folder):
            raise Refusal('"{}" is not a folder.'.format(folder))
        running = running_programs()
        if running:
            raise Refusal(
                "{} is running. Quit Drakkar (and stop drakkar-host on a server), then run this again.".format(
                    " and ".join(running)
                )
            )
        plan, notes = [], []
        plan_state(folder, plan, notes)
        plan_backlogs(folder, plan, notes)
        note_leftovers(folder, notes)
        print("Data folder: {}".format(folder))
        if not plan:
            print("Nothing to convert: the data is in the formats remote mode reads.")
        elif options.dry_run:
            print("Would convert:")
            for name, change, _ in plan:
                print("  {}: {}".format(name, change))
        else:
            backup = make_backup(folder)
            print("Backup: {}".format(backup))
            print("Converted:")
            rollback = "  rm -rf {} && mv {} {}".format(quoted(folder), quoted(backup), quoted(folder))
            for name, change, convert in plan:
                try:
                    convert()
                except (OSError, ValueError) as error:
                    print("{} not converted: {}".format(name, error), file=sys.stderr)
                    print("Run the script again, or put the backup back with:\n" + rollback, file=sys.stderr)
                    return 1
                print("  {}: {}".format(name, change))
            print("To go back: quit Drakkar, then run")
            print(rollback)
        for note in notes:
            print("Note: " + note)
        return 0
    except Refusal as refusal:
        print("Not converted: {}".format(refusal), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
