---
kind: tool-check
title: No needless comments
enabled: true
about: Before a code edit or a git commit, finds new comments and asks the agent about each one once, by the “Code comments” rule: remove a retelling, repeat the call to keep a real why. Remembers what it asked in .git/drakkar-comments-seen, or in the temporary folder where there is no git; skips merges and squash merges
timing: before
tools: Edit, Write, MultiEdit, Bash: git commit*, Bash: git -C * commit*
action: command
time-limit: 30
---

#!/usr/bin/python3 -I
import fcntl
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time

C_STYLE = {
    "php", "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "vue", "svelte",
    "go", "swift", "java", "kt", "kts", "scala", "groovy", "c", "h", "cc", "cpp",
    "hpp", "m", "mm", "cs", "rs", "dart", "css", "scss", "less",
}
HASH_STYLE = {"py", "rb"}

DIRECTIVE = re.compile(
    r"^(@phpstan-|@psalm-|@ts-|@jsx|@vite-ignore|@codeCoverageIgnore|@noinspection|"
    r"@license|@preserve|@generated|eslint|prettier-ignore|biome-ignore|istanbul ignore|"
    r"c8 ignore|webpack|noinspection|phpcs:|nolint|go:|\+build|swiftlint:|swift-format-ignore|"
    r"sourcery:|MARK:|#?region\b|#?endregion\b|noqa|type:|pyright:|mypy:|pylint:|pragma|"
    r"fmt:|isort:|-\*-|rubocop:|frozen_string_literal|NOSONAR|<reference|language=)",
    re.IGNORECASE,
)
TOKEN = re.compile(r"[\"'`/#]")
COMMIT = re.compile(r"\bgit\b(?:\s+-C\s+(\"[^\"]+\"|'[^']+'|\S+)|\s+-c\s+\S+|\s+--?[\w-]+(?:=\S+)?)*\s+commit\b")
REWRAPPED = 20
SHOWN = 10
SHOWN_CHARS = 100
SHOWN_FILES = 10
SHOWN_NUMBERS = 12
REMEMBERED = 2000
MEMORY = "drakkar-comments-seen"
TIME_BUDGET = 8
GO_DECL = re.compile(r"^\s*(func|type|var|const|package)\b|^\s*[A-Z]\w*")


def lex(src, ext):
    hash_comments = ext in HASH_STYLE or ext == "php"
    slash_comments = ext in C_STYLE
    triple = {"py": ('"""', "'''"), "dart": ('"""', "'''")}.get(
        ext, ('"""',) if ext in {"swift", "kt", "kts", "java", "scala", "groovy"} else ()
    )
    backtick = ext in {"js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "vue", "svelte", "go"}
    out = []
    i, n = 0, len(src)
    while True:
        token = TOKEN.search(src, i)
        if not token:
            break
        i = token.start()
        c = src[i]
        if triple and src.startswith(triple, i):
            end = src.find(src[i:i + 3], i + 3)
            i = n if end < 0 else end + 3
            continue
        if c in "\"'" or (c == "`" and backtick):
            j = i + 1
            while j < n and src[j] != c:
                if src[j] == "\\" and not (c == "`" and ext == "go"):
                    j += 1
                elif src[j] == "\n" and c != "`":
                    break
                j += 1
            if j < n and src[j] == c:
                i = j + 1
            else:
                i += 1
            continue
        line_start = src.rfind("\n", 0, i) + 1
        trailing = src[line_start:i].strip() != ""
        if slash_comments and src.startswith("//", i):
            end = src.find("\n", i)
            end = n if end < 0 else end
            raw = src[i:end]
            doc = raw.startswith(("///", "//!")) and not raw.startswith("////")
            out.append({"raw": raw, "body": raw.lstrip("/!").strip(), "doc": doc,
                         "trailing": trailing, "end": end})
            i = end
            continue
        if slash_comments and src.startswith("/*", i):
            end = src.find("*/", i + 2)
            end = n if end < 0 else end + 2
            raw = src[i:end]
            doc = raw.startswith("/**") and raw != "/**/"
            lines = [re.sub(r"^\s*\*+\s?", "", l).strip() for l in raw[2:-2].lstrip("*").split("\n")]
            body = "\n".join(l for l in lines if l)
            out.append({"raw": raw, "body": body, "doc": doc, "trailing": trailing, "end": end})
            i = end
            continue
        if hash_comments and c == "#" and not (ext == "php" and src.startswith("#[", i)):
            end = src.find("\n", i)
            end = n if end < 0 else end
            raw = src[i:end]
            if not (raw.startswith("#!") and i == 0):
                out.append({"raw": raw, "body": raw.lstrip("#").strip(), "doc": False,
                             "trailing": trailing, "end": end})
            i = end
            continue
        i += 1
    return out


def go_doc(src, comment):
    rest = src[comment["end"]:comment["end"] + 4000].split("\n")[1:]
    for line in rest:
        s = line.strip()
        if not s:
            return False
        if s.startswith("//"):
            continue
        return bool(GO_DECL.match(line))
    return False


def needs_review(src, comment, ext):
    body = comment["body"]
    if not body:
        return False
    if DIRECTIVE.match(body):
        return False
    if comment["doc"] and body.lstrip().startswith("@"):
        return False
    if ext == "go" and not comment["trailing"] and go_doc(src, comment):
        return False
    return True


def norm(text):
    return re.sub(r"\s+", " ", text).strip()


def comments(src, ext):
    found = []
    for c in lex(src, ext):
        if needs_review(src, c, ext):
            c["line"] = src.count("\n", 0, c["end"] - len(c["raw"])) + 1
            found.append((norm(c["body"]), c))
    return found


def added(old, new):
    pool = {}
    for key, _ in old:
        pool[key] = pool.get(key, 0) + 1
    old_text = " ".join(key for key, _ in old)
    known = []
    for _, key, _ in new:
        same = pool.get(key, 0) > 0
        if same:
            pool[key] -= 1
        known.append(same or (len(key) >= REWRAPPED and key in old_text))
    result = []
    for i, (name, key, c) in enumerate(new):
        beside_known = any(known[max(i - 1, 0):i + 2])
        if not known[i] and not (beside_known and key in old_text):
            result.append((name, c))
    return result


def checked(ext):
    return ext in C_STYLE or ext in HASH_STYLE


def extension(path):
    name = os.path.basename(path).lower()
    if name.endswith(".blade.php") or name.endswith((".min.js", ".min.css")):
        return ""
    if re.search(r"/(vendor|node_modules|\.build|build|dist|Pods)/", path):
        return ""
    return name.rsplit(".", 1)[-1] if "." in name else ""


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def in_edit(tool, inp):
    path = inp.get("file_path") or ""
    ext = extension(path)
    if not checked(ext):
        return []
    if tool == "Write":
        pairs = [(read(path), inp.get("content") or "")]
    elif tool == "MultiEdit":
        pairs = [(e.get("old_string") or "", e.get("new_string") or "") for e in inp.get("edits") or []]
    else:
        pairs = [(inp.get("old_string") or "", inp.get("new_string") or "")]
    old = [c for before, _ in pairs for c in comments(before, ext)]
    new = [(path, key, c) for _, after in pairs for key, c in comments(after, ext)]
    return added(old, new)


def git(folder, *args, **kw):
    env = dict(os.environ, GIT_OPTIONAL_LOCKS="0")
    return subprocess.run(
        ["git", "-C", folder] + list(args), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        env=env, timeout=5, check=True, **kw
    ).stdout


def names(output):
    return [n for n in output.decode("utf-8", "replace").split("\0") if n]


def blobs(folder, specs):
    out = git(folder, "cat-file", "--batch", input="".join(s + "\n" for s in specs).encode())
    result, at = [], 0
    for _ in specs:
        end = out.index(b"\n", at)
        header = out[at:end].split()
        at = end + 1
        if header[-1] == b"missing" or len(header) != 3:
            result.append("")
            continue
        size = int(header[2])
        result.append(out[at:at + size].decode("utf-8", "replace"))
        at += size + 1
    return result


def words(text):
    try:
        return shlex.split(text)
    except ValueError:
        return text.split()


def commit_folder(cwd, before, match):
    folder = cwd
    for target in re.findall(r"(?:^|[;&|(\n])\s*cd\s+(\"[^\"]+\"|'[^']+'|[^\s;&|)]+)", before):
        folder = os.path.join(folder, os.path.expanduser(words(target)[0]))
    if match.group(1):
        folder = os.path.join(folder, os.path.expanduser(words(match.group(1))[0]))
    return folder


def in_commit(command, cwd):
    match = COMMIT.search(command)
    if not match:
        return []
    before = command[:match.start()]
    folder = commit_folder(cwd, before, match)
    root = git(folder, "rev-parse", "--show-toplevel").decode().strip()
    git_dir = git(folder, "rev-parse", "--absolute-git-dir").decode().strip()
    if any(os.path.exists(os.path.join(git_dir, f)) for f in ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "SQUASH_MSG")):
        return []

    unquoted = re.sub(r"\"(?:\\.|[^\"\\])*\"|'[^']*'", "''", command[match.end():])
    options = re.split(r"[\n;&|<]", unquoted, maxsplit=1)[0]
    adds = re.findall(r"\bgit\b[^\n;&|]*?\s(?:add|stage)\b([^\n;&|]*)", before)
    every = bool(re.search(r"(?:^|\s)(?:--all\b|-(?!-)[b-zA-Z]*a)", options))
    diff = ("diff", "--name-only", "--no-renames", "-z")
    staged = names(git(root, *diff, "--cached", "HEAD"))
    working = names(git(root, *diff, "HEAD")) if every else []
    for args in adds:
        paths = [w for w in words(args) if not w.startswith("-")]
        if not paths or re.search(r"[$`]", args):
            paths = ["."] if paths else [":/"]
        working += names(git(folder, *diff, "HEAD", "--", *paths))
        working += names(git(folder, "ls-files", "--full-name", "-o", "--exclude-standard", "-z", "--", *paths))

    from_disk = set(working)
    files = [f for f in sorted(from_disk | set(staged)) if checked(extension("/" + f)) and "\n" not in f]
    if not files:
        return []
    was = blobs(root, ["HEAD:" + f for f in files])
    index = [f for f in files if f not in from_disk]
    now = dict(zip(index, blobs(root, [":" + f for f in index]) if index else []))

    deadline = time.monotonic() + TIME_BUDGET
    old, new = [], []
    for f, text in zip(files, was):
        if time.monotonic() > deadline:
            return []
        ext = extension("/" + f)
        old += comments(text, ext)
        new += [(f, k, c) for k, c in comments(now[f] if f in now else read(os.path.join(root, f)), ext)]
    return added(old, new)


def fingerprint(path, comment):
    text = os.path.basename(path) + "\0" + norm(comment["body"])
    return hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()[:16]


def git_memory(folder):
    while not os.path.isdir(folder) and os.path.dirname(folder) != folder:
        folder = os.path.dirname(folder)
    shared = git(folder, "rev-parse", "--git-common-dir").decode().strip()
    return os.path.join(folder, shared, MEMORY)


def temporary_memory(folder):
    key = hashlib.sha256(os.path.realpath(folder).encode("utf-8", "replace")).hexdigest()[:16]
    return os.path.join(tempfile.gettempdir(), MEMORY + "-" + key)


def open_memory(folder):
    try:
        return open(git_memory(folder), "a+", encoding="ascii")
    except (OSError, ValueError, subprocess.SubprocessError):
        return open(temporary_memory(folder), "a+", encoding="ascii")


def not_seen(found, folder):
    try:
        with open_memory(folder) as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            f.seek(0)
            seen = f.read().split()
            known = set(seen)
            marks = [fingerprint(path, c) for path, c in found]
            fresh = [item for item, mark in zip(found, marks) if mark not in known]
            if fresh:
                current = list(dict.fromkeys(marks))
                renewed = set(current)
                kept = [mark for mark in seen if mark not in renewed] + current
                f.seek(0)
                f.truncate()
                f.write("\n".join(kept[-REMEMBERED:]) + "\n")
            return fresh
    except (OSError, ValueError):
        # Without memory every retry would be stopped again, so the call could never pass.
        return []


def report(found, numbered):
    paths = list(dict.fromkeys(path for path, _ in found))
    bases = [os.path.basename(path) for path in paths]
    label = {p: b if bases.count(b) == 1 else p for p, b in zip(paths, bases)}
    lines = []
    for path, c in found[:SHOWN]:
        text = norm(c["raw"])
        if len(text) > SHOWN_CHARS:
            text = text[:SHOWN_CHARS - 3] + "..."
        place = "%s:%d" % (label[path], c["line"]) if numbered else label[path]
        lines.append("  %s: %s" % (place, text))
    rest = {}
    for path, c in found[SHOWN:]:
        rest.setdefault(path, []).append(c["line"])
    if rest:
        lines.append("  … and %d more:" % (len(found) - SHOWN))
    for path, at in list(rest.items())[:SHOWN_FILES]:
        if not numbered:
            lines.append("  %s: %d" % (label[path], len(at)))
            continue
        more = " and %d more" % (len(at) - SHOWN_NUMBERS) if len(at) > SHOWN_NUMBERS else ""
        lines.append("  %s: lines %s%s" % (label[path], ", ".join(map(str, at[:SHOWN_NUMBERS])), more))
    if len(rest) > SHOWN_FILES:
        lines.append("  … and %d more files" % (len(rest) - SHOWN_FILES))
    return "\n".join(lines)


def main():
    data = json.load(sys.stdin)
    tool = data.get("tool_name", "")
    inp = data.get("tool_input") or {}
    cwd = data.get("cwd") or os.getcwd()
    if tool == "Bash":
        command = inp.get("command") or ""
        found = in_commit(command, cwd)
        match = COMMIT.search(command)
        folder = commit_folder(cwd, command[:match.start()], match) if match else cwd
    else:
        found = in_edit(tool, inp)
        folder = os.path.dirname(os.path.join(cwd, inp.get("file_path") or ""))
    if found:
        found = not_seen(found, folder)
    if not found:
        return 0

    print(
        "This call did not run: it adds comments.\n%s\n"
        "Follow the “Code comments” rule: remove them, or let a clear name say it. To keep one, "
        "repeat the call — only for a why no name can carry (an external system's rule, a workaround "
        "with its link, a surprising edge case) or a public API doc that adds to the signature. "
        "Never for a doc comment (///, /** */, a docstring, PHPDoc, JSDoc) that retells a parameter, "
        "a field, a type or a function's name."
        % report(found, tool in ("Bash", "Write"))
    )
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
