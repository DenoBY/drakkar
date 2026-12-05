"""What each claude of the site's pictures does (SiteShotsScenario, Scripts/site_shots.sh), for Scripts/replay-claude.py.

The project is SiteSample's bookmarks: every edit here applies to its files as the scenario makes them.
"""
MODEL = "Opus 5.5"
PLAN = "Claude Max"
LIMITS = {"five_hour": (23, 2.4), "seven_day": (41, 70)}

HEALTH_TEST = '''import json
import threading
import unittest
from http.server import HTTPServer
from urllib.request import urlopen

from bookmarks import app


class HealthTest(unittest.TestCase):
    def setUp(self) -> None:
        self.server = HTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def test_health(self) -> None:
        app.store.add("https://example.com")
        port = self.server.server_address[1]
        with urlopen(f"http://127.0.0.1:{port}/health") as answer:
            body = json.load(answer)
        self.assertEqual(body["status"], "ok")
        self.assertGreaterEqual(body["uptime_seconds"], 0)
        self.assertEqual(body["bookmarks"], len(app.store.all()))


if __name__ == "__main__":
    unittest.main()
'''

DELETE_TEST = '''import threading
import unittest
from http.server import HTTPServer
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from bookmarks import app


class DeleteTest(unittest.TestCase):
    def setUp(self) -> None:
        self.server = HTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}/bookmarks/"

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def delete(self, bookmark_id: int) -> int:
        try:
            with urlopen(Request(self.base + str(bookmark_id), method="DELETE")) as answer:
                return answer.status
        except HTTPError as error:
            return error.code

    def test_delete(self) -> None:
        bookmark = app.store.add("https://example.com")
        self.assertEqual(self.delete(bookmark.id), 204)
        self.assertEqual(self.delete(bookmark.id), 404)


if __name__ == "__main__":
    unittest.main()
'''

SQLITE_STORE = '''"""Bookmarks kept in SQLite, with the methods of Store."""
import os
import sqlite3
from datetime import datetime
from pathlib import Path

from bookmarks.store import Bookmark


class SqliteStore:
    def __init__(self, path: str = "") -> None:
        path = path or os.environ.get("BOOKMARKS_DB") or str(Path.home() / ".bookmarks" / "db.sqlite")
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        self._db = sqlite3.connect(path)
        self._db.execute(
            "CREATE TABLE IF NOT EXISTS bookmarks"
            " (id INTEGER PRIMARY KEY, url TEXT NOT NULL, title TEXT NOT NULL, created TEXT NOT NULL)"
        )

    def add(self, url: str, title: str = "") -> Bookmark:
        bookmark = Bookmark(url=url, title=title)
        self._db.execute(
            "INSERT INTO bookmarks VALUES (?, ?, ?, ?)",
            (bookmark.id, bookmark.url, bookmark.title, bookmark.created.isoformat()),
        )
        self._db.commit()
        return bookmark

    def all(self) -> list[Bookmark]:
        rows = self._db.execute("SELECT id, url, title, created FROM bookmarks ORDER BY created DESC, id DESC")
        return [
            Bookmark(url=url, title=title, id=id, created=datetime.fromisoformat(created))
            for id, url, title, created in rows
        ]

    def remove(self, bookmark_id: int) -> bool:
        removed = self._db.execute("DELETE FROM bookmarks WHERE id = ?", (bookmark_id,)).rowcount
        self._db.commit()
        return removed > 0
'''

SQLITE_TEST = '''import tempfile
import unittest
from pathlib import Path

from bookmarks.sqlite_store import SqliteStore


class SqliteStoreTest(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = tempfile.TemporaryDirectory()
        self.store = SqliteStore(str(Path(self.folder.name) / "db.sqlite"))

    def tearDown(self) -> None:
        self.folder.cleanup()

    def test_newest_first(self) -> None:
        self.store.add("https://example.com/a")
        self.store.add("https://example.com/b")
        self.assertEqual([b.url for b in self.store.all()], ["https://example.com/b", "https://example.com/a"])

    def test_remove(self) -> None:
        bookmark = self.store.add("https://example.com")
        self.assertTrue(self.store.remove(bookmark.id))
        self.assertFalse(self.store.remove(bookmark.id))


if __name__ == "__main__":
    unittest.main()
'''

CHANGELOG = '''# Changelog

## Unreleased

### Added

- `GET /health` answers the status, the uptime and the number of bookmarks.

### Fixed

- Bookmarks take only `http://` and `https://` URLs.
'''

ROUTES = '''        if self.path == "/bookmarks":
            self.reply(200, [b.to_dict() for b in store.all()])
        else:
'''
HEALTH_ROUTE = '''        if self.path == "/bookmarks":
            self.reply(200, [b.to_dict() for b in store.all()])
        elif self.path == "/health":
            self.reply(200, {
                "status": "ok",
                "uptime_seconds": int(time.monotonic() - started),
                "bookmarks": len(store.all()),
            })
        else:
'''
DELETE_ROUTE = '''    def do_DELETE(self) -> None:
        prefix = "/bookmarks/"
        tail = self.path[len(prefix):]
        if self.path.startswith(prefix) and tail.isdigit() and store.remove(int(tail)):
            self.send_response(204)
            self.end_headers()
        else:
            self.reply(404, {"error": "not found"})

    def reply(self, status: int, body: object) -> None:
'''
ADD = '''    def add(self, url: str, title: str = "") -> Bookmark:
        bookmark = Bookmark(url=url, title=title)
'''
CHECKED_ADD = '''    def add(self, url: str, title: str = "") -> Bookmark:
        if not url.startswith(("http://", "https://")):
            raise ValueError(f"not an http or https URL: {url}")
        bookmark = Bookmark(url=url, title=title)
'''
REMOVE_TEST = "    def test_remove(self) -> None:\n"
SCHEME_TEST = '''    def test_rejects_other_schemes(self) -> None:
        with self.assertRaises(ValueError):
            Store().add("javascript:alert(1)")

    def test_remove(self) -> None:
'''
MAIN = '''def main(port: int = 8000) -> None:
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
'''
PORT_MAIN = '''def main() -> None:
    port = int(os.environ.get("PORT", "8000"))
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
'''
README_TESTS = "Tests: `python3 -m unittest`.\n"
README_PORT = (
    "The server listens on port 8000; set `PORT` for another: `PORT=9000 python3 -m bookmarks.app`.\n"
    "\n"
    "Tests: `python3 -m unittest`.\n"
)

LEAD_TASKS = {
    "delete-endpoint": "Add DELETE /bookmarks/<id> to bookmarks/app.py, with a test in tests/test_app.py.",
    "port-option": "Let python3 -m bookmarks.app take its port from a PORT variable, and say so in README.md.",
}

TURNS = {
    "bookmarks:feature/health-endpoint": {
        "Add a GET /health": [
            ("title", "Add GET /health endpoint"),
            ("think", 1.2, "Pondering"),
            ("tool", "Read", "bookmarks/app.py", "Read 48 lines", 0.4),
            ("change", "bookmarks/app.py", "import json\n", "import json\nimport time\n"),
            ("change", "bookmarks/app.py", "store = Store()\n", "store = Store()\nstarted = time.monotonic()\n"),
            ("change", "bookmarks/app.py", ROUTES, HEALTH_ROUTE),
            ("write", "tests/test_app.py", HEALTH_TEST),
            ("think", 0.8, "Pondering"),
            ("say", "Added GET /health to bookmarks/app.py: it answers the status, the uptime in seconds and the "
                    "number of bookmarks. tests/test_app.py checks all three; I ran nothing, as you asked."),
            ("done", "Brewed for 52s"),
        ],
        "AskUserQuestion": [
            ("think", 1.4, "Pondering"),
            ("question", "Version", "Should GET /health also return the app's version?", [
                ("Yes", "Add a version field next to the status"),
                ("No", "Keep the status, the uptime and the count"),
            ]),
        ],
    },
    "bookmarks:fix/validate-urls": [
        ("title", "Reject non-http bookmark URLs"),
        ("think", 1.0, "Noodling"),
        ("tool", "Read", "bookmarks/store.py", "Read 41 lines", 0.4),
        ("tool", "Read", "tests/test_store.py", "Read 22 lines", 0.3),
        ("think", 0.8, "Noodling"),
        ("ask_change", "bookmarks/store.py", ADD, CHECKED_ADD),
        ("think", 1.0, "Noodling"),
        ("tool", "Read", "bookmarks/app.py", "Read 48 lines", 0.6),
        ("think", 4.0, "Noodling"),
        ("ask_change", "tests/test_store.py", REMOVE_TEST, SCHEME_TEST),
        ("say", "Store.add now raises ValueError for a URL that is not http:// or https://, and "
                "tests/test_store.py checks it with a javascript: link."),
        ("done", "Brewed for 1m 12s"),
    ],
    "bookmarks:feature/pagination": {
        "Run the test suite": [
            ("title", "Paginate GET /bookmarks"),
            ("think", 0.8, "Percolating"),
            ("bash", "python3 -m unittest", 3600,
             "Ran 3 tests in 41.873s\n\nOK"),
        ],
        "AskUserQuestion": [
            ("think", 1.2, "Percolating"),
            ("question", "Limit", "Should ?limit=0 be allowed?", [
                ("No", "Answer 400 for a limit below 1"),
                ("Yes", "Answer an empty list"),
            ]),
        ],
    },
    "bookmarks:main": {
        "CHANGELOG": [
            ("title", "Add CHANGELOG with Unreleased section"),
            ("think", 1.2, "Pondering"),
            ("tool", "Read", "README.md", "Read 12 lines", 0.4),
            ("write", "CHANGELOG.md", CHANGELOG),
            ("say", "Added CHANGELOG.md with an Unreleased section: GET /health under Added, the http and https "
                    "check under Fixed."),
            ("done", "Brewed for 18s"),
        ],
        "Hand two tasks": [
            ("title", "Hand off DELETE and PORT tasks"),
            ("think", 1.4, "Pondering"),
            ("mcp", "create_workspaces",
             {"tasks": [{"name": name, "type": "feature", "task": task} for name, task in LEAD_TASKS.items()]},
             'tasks: [{"name": "delete-endpoint", …}, {"name": "port-option", …}]',
             "Created delete-endpoint and port-option; their agents started"),
            ("say", "Waiting for both reports."),
            ("done", "Brewed for 9s"),
        ],
        "Drakkar: reports": [
            ("think", 1.0, "Pondering"),
            ("reported", list(LEAD_TASKS), "Waiting for %s.", [
                ("table", ["Workspace", "Branch", "Result"], [
                    ["delete-endpoint", "feature/delete-endpoint", "DELETE with a test"],
                    ["port-option", "feature/port-option", "PORT, in README"],
                ]),
                ("done", "Brewed for 4s"),
            ]),
        ],
    },
    "bookmarks:feature/delete-endpoint": {
        "DELETE": [
            ("title", "Add DELETE /bookmarks/<id>"),
            ("think", 1.0, "Pondering"),
            ("tool", "Read", "bookmarks/app.py", "Read 48 lines", 0.4),
            ("change", "bookmarks/app.py", "    def reply(self, status: int, body: object) -> None:\n", DELETE_ROUTE),
            ("write", "tests/test_app.py", DELETE_TEST),
            ("say", "Added DELETE /bookmarks/<id>, which answers 204 or 404, with a test in tests/test_app.py."),
            ("done", "Brewed for 31s"),
        ],
        "In one sentence": [
            ("think", 1.0, "Pondering"),
            ("say", "I added DELETE /bookmarks/<id> to bookmarks/app.py and a test for it in tests/test_app.py."),
            ("done", "Brewed for 3s"),
        ],
    },
    "bookmarks:feature/port-option": {
        "PORT variable": [
            ("title", "Read the port from PORT"),
            ("think", 1.0, "Pondering"),
            ("tool", "Read", "bookmarks/app.py", "Read 48 lines", 0.4),
            ("change", "bookmarks/app.py", "import json\n", "import json\nimport os\n"),
            ("change", "bookmarks/app.py", MAIN, PORT_MAIN),
            ("change", "README.md", README_TESTS, README_PORT),
            ("say", "python3 -m bookmarks.app now takes its port from PORT, 8000 by default, and README.md says so."),
            ("done", "Brewed for 27s"),
        ],
        "In one sentence": [
            ("think", 1.0, "Pondering"),
            ("say", "The server reads its port from the PORT variable now, and the README shows how to set it."),
            ("done", "Brewed for 3s"),
        ],
        "Which variable": [
            ("think", 0.8, "Pondering"),
            ("say", "PORT, read in main() of bookmarks/app.py."),
            ("done", "Brewed for 2s"),
        ],
        "its default": [
            ("think", 0.8, "Pondering"),
            ("say", "8000, when PORT is not set."),
            ("done", "Brewed for 2s"),
        ],
    },
    "bookmarks:feature/migrate-sqlite": [
        ("title", "Add SQLite store"),
        ("think", 1.0, "Simmering"),
        ("cue", "sqlite", "Simmering"),
        ("tool", "Read", "bookmarks/store.py", "Read 41 lines", 0.6),
        ("think", 0.6, "Simmering"),
        ("write", "bookmarks/sqlite_store.py", SQLITE_STORE),
        ("write", "tests/test_sqlite_store.py", SQLITE_TEST),
        ("think", 0.5, "Simmering"),
        ("run", "python3 -B -m unittest tests.test_sqlite_store", -3),
        ("run", "git add -A && git commit -m 'Add a SQLite store'", 1),
        ("say", "Added SqliteStore in bookmarks/sqlite_store.py with the methods of Store, kept in "
                "~/.bookmarks/db.sqlite; its two tests pass, and it's committed."),
        ("done", "Brewed for 52s"),
    ],
    "bookmarks:*": [
        ("think", 1.0, "Pondering"),
        ("tool", "Read", "tests/test_large.py", "Read 15 lines", 0.4),
        ("think", 3600, "Pondering"),
    ],
    "scratch": {
        "422": [
            ("think", 1.6, "Pondering"),
            ("say", "422 Unprocessable Content: the server understood the request and its format, but cannot act on "
                    "what it says, such as a field that fails validation."),
            ("done", "Brewed for 3s"),
        ],
        "jq": [
            ("think", 1.4, "Pondering"),
            ("say", "jq -r '.[].url'"),
            ("done", "Brewed for 2s"),
        ],
    },
}

# How each folder's claude may edit: the line under the prompt.
MODES = {"bookmarks:fix/validate-urls": "manual", "scratch": "manual"}

# The answers of `claude -p`, the automations' runs, by words of their prompts.
HEADLESS = {
    "three risks": (
        "**Three risks**, most important first:\n\n"
        "1. **A bad body breaks POST /bookmarks** (`bookmarks/app.py`). The `Content-Length` read and `json.loads` "
        "sit outside the `try`, so malformed JSON drops the connection instead of answering 400.\n"
        "2. **Any string is stored as a URL** (`bookmarks/store.py`). `Store.add` takes `javascript:` links and "
        "empty strings alike.\n"
        "3. **The large-library test is slow** (`tests/test_large.py`). `insert(0, …)` shifts the whole list on "
        "every add, so its 800,000 adds take minutes."
    ),
    "README.md": (
        "What the README misses about the API in `bookmarks/app.py`:\n\n"
        "- It never says the server listens on `127.0.0.1:8000` only.\n"
        "- It doesn't show the fields of a bookmark (`id`, `url`, `title`, `created`) or that the list comes newest "
        "first.\n"
        "- It leaves out the errors: `400` for a body without `url`, `404` for any other path."
    ),
}
