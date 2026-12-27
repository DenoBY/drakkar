"""What each agent of the site's pictures does (SiteShotsScenario, Scripts/site_shots.sh), for Scripts/replay-claude.py
and Scripts/replay-codex.py.

The project is SiteSample's bookmarks: every edit here applies to its files as the scenario makes them.
"""
MODEL = "Opus 5.6"
MODEL_ID = "claude-opus-5-6"
PLAN = "Claude Max"
LIMITS = {"five_hour": (62, 3.4), "seven_day": (41, 70)}
CODEX_LIMITS = {"five_hour": (24, 2.2), "seven_day": (31, 100)}
CODEX_MODEL = ("gpt-6.2-sol", "GPT-6.2 Sol", "medium")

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
        self.assertEqual(body["bookmarks"], app.store.count())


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
                "bookmarks": store.count(),
            })
        else:
'''
STORE_REMOVE = "    def remove(self, bookmark_id: int) -> bool:\n"
STORE_COUNT = '''    def count(self) -> int:
        return len(self._items)

    def remove(self, bookmark_id: int) -> bool:
'''
REMOVE_ASSERT = "        self.assertFalse(store.remove(bookmark.id))\n"
COUNT_TEST = '''        self.assertFalse(store.remove(bookmark.id))

    def test_count(self) -> None:
        store = Store()
        store.add("https://example.com/a")
        store.add("https://example.com/b")
        self.assertEqual(store.count(), 2)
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
HTTP_IMPORT = "from http.server import BaseHTTPRequestHandler, HTTPServer\n"
PAGES_IMPORT = (
    "from http.server import BaseHTTPRequestHandler, HTTPServer\n"
    "from urllib.parse import parse_qs, urlparse\n"
)
PAGES_ROUTE = '''        url = urlparse(self.path)
        if url.path == "/bookmarks":
            query = parse_qs(url.query)
            limit = min(int(query.get("limit", ["50"])[0]), 200)
            offset = int(query.get("offset", ["0"])[0])
            self.reply(200, [b.to_dict() for b in store.all()[offset:offset + limit]])
        else:
'''
PAGES_TEST = '''import json
import threading
import unittest
from http.server import HTTPServer
from urllib.request import urlopen

from bookmarks import app


class PaginationTest(unittest.TestCase):
    def setUp(self) -> None:
        app.store = app.Store()
        for n in range(5):
            app.store.add(f"https://example.com/{n}")
        self.server = HTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}/bookmarks"

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def urls(self, query: str) -> list[str]:
        with urlopen(self.base + query) as answer:
            return [b["url"] for b in json.load(answer)]

    def test_limit(self) -> None:
        self.assertEqual(len(self.urls("?limit=2")), 2)

    def test_offset(self) -> None:
        self.assertEqual(self.urls("?offset=4"), ["https://example.com/0"])

    def test_limit_is_capped(self) -> None:
        self.assertEqual(len(self.urls("?limit=5000")), 5)


if __name__ == "__main__":
    unittest.main()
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
        "# Review comments": [
            ("think", 1.6, "Pondering"),
            ("say", "app.py L9: monotonic() never jumps when the clock is set, so the uptime can't go backwards.\n"
                    "app.py L18: Not yet: the app has no version to return. I can add __version__ for it.\n"
                    "store.py L38: No: HTTPServer serves one request at a time, so add() never runs during it.\n"
                    "test_store.py L23: It does: len([]) is 0. I can add the empty case to test_count."),
            ("done", "Brewed for 7s"),
        ],
        "Add a GET /health": [
            ("title", "Add GET /health endpoint"),
            ("think", 1.2, "Pondering"),
            ("tool", "Read", "bookmarks/app.py", "Read 48 lines", 0.4),
            ("tool", "Read", "bookmarks/store.py", "Read 41 lines", 0.3),
            ("change", "bookmarks/store.py", STORE_REMOVE, STORE_COUNT),
            ("change", "bookmarks/app.py", "import json\n", "import json\nimport time\n"),
            ("change", "bookmarks/app.py", "store = Store()\n", "store = Store()\nstarted = time.monotonic()\n"),
            ("change", "bookmarks/app.py", ROUTES, HEALTH_ROUTE),
            ("change", "tests/test_store.py", REMOVE_ASSERT, COUNT_TEST),
            ("write", "tests/test_app.py", HEALTH_TEST),
            ("think", 0.8, "Pondering"),
            ("say", "Added GET /health to bookmarks/app.py: the status, the uptime in seconds and the number of "
                    "bookmarks, which the new Store.count() gives without copying the list. tests/test_app.py and "
                    "tests/test_store.py cover both; I ran nothing, as you asked."),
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
    "bookmarks:feature/pagination": {
        "Run the test suite": [
            ("title", "Paginate GET /bookmarks"),
            ("think", 0.8, "Percolating"),
            ("bash", "python3 -m unittest", 20, "Ran 3 tests in 41.873s\n\nOK"),
            ("tool", "Read", "bookmarks/app.py", "Read 48 lines", 0.4),
            ("change", "bookmarks/app.py", HTTP_IMPORT, PAGES_IMPORT),
            ("change", "bookmarks/app.py", ROUTES, PAGES_ROUTE),
            ("write", "tests/test_pagination.py", PAGES_TEST),
            ("run", "git add -A && git commit -q -m 'Paginate GET /bookmarks' && git log --oneline -1", 1),
            ("think", 0.8, "Percolating"),
            ("bash", "python3 -m unittest", 3600, "Ran 6 tests in 42.310s\n\nOK"),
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
            ("run", "git add CHANGELOG.md && git commit -q -m 'Add a CHANGELOG' && git log --oneline -1", 1),
            ("say", "Added and committed CHANGELOG.md with an Unreleased section: GET /health under Added, the "
                    "http and https check under Fixed."),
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

CODEX_TURNS = {
    "bookmarks:fix/validate-urls": [
        ("think", 0.6),
        ("title", "Reject non-http bookmark URLs"),
        ("think", 0.4),
        ("read", "bookmarks/store.py", 0.4),
        ("read", "tests/test_store.py", 0.3),
        ("think", 0.6),
        ("say", "Every bookmark goes through Store.add, so the check belongs at its top, before the bookmark is made."),
        ("think", 0.4),
        ("ask_change", "bookmarks/store.py", ADD, CHECKED_ADD),
        ("think", 1.0),
        ("read", "bookmarks/app.py", 0.6),
        ("think", 4.0),
        ("ask_change", "tests/test_store.py", REMOVE_TEST, SCHEME_TEST),
        ("answer", "Store.add now raises ValueError for a URL that is not http:// or https://, and "
                   "tests/test_store.py checks it with a javascript: link.", 72),
    ],
}

# How each folder's claude may edit: the line under the prompt.
MODES = {"scratch": "manual"}

# What a claude answers with `-p`, by words of its prompt: the automation's README check, answered in the Inbox's film,
# and the question about the health agent's lines in the Ask panel of Review.
HEADLESS = {
    "Add the API's errors to the README?": "Added an Errors section under the curl examples in README.md: the 400 for "
                                           "a body without url and the 404 for any other path.",
    "Why count() and not": "`count()` returns `len(self._items)` (`bookmarks/store.py:38`). `len(store.all())` "
                           "would copy the whole list first (`bookmarks/store.py:35`), on every health check.\n\n"
                           "The agent of this workspace added `count()` for `/health` in its session for that "
                           "reason: the count without copying the list.",
}
