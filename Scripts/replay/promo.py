"""What each claude of the promo film does (PromoScenario, Scripts/promo.sh), for Scripts/replay-claude.py."""
MODEL = "Opus 5.5"
PLAN = "Claude Max"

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
COUNT_OLD = (
    '    def all(self) -> list[Bookmark]:\n'
    '        return list(self._items)\n'
)
COUNT_NEW = COUNT_OLD + (
    '\n'
    '    def count(self) -> int:\n'
    '        return len(self._items)\n'
)
HEALTH_COUNT_OLD = '"bookmarks": len(store.all()),'
HEALTH_COUNT_NEW = '"bookmarks": store.count(),'
VERSION_OLD = 'ROUTES = {"/health": health}\n'
VERSION_NEW = (
    'def version() -> dict:\n'
    '    return {"version": "1.2.0"}\n'
    '\n'
    '\n'
    'ROUTES = {"/health": health, "/version": version}\n'
)

TURNS = {
    "bookmarks:feature/health-endpoint": {
        "# Review comments": [
            ("think", 1.2, "Pondering"),
            ("change", "bookmarks/store.py", COUNT_OLD, COUNT_NEW),
            ("change", "bookmarks/app.py", HEALTH_COUNT_OLD, HEALTH_COUNT_NEW),
            ("run", 'git commit -am "Count bookmarks without copying the list"', 1),
            ("say", "Added Store.count(); /health uses it, so counting no longer copies the list."),
            ("done", "Brewed for 9s"),
        ],
        "": [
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
    },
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
        ("think", 0.5, "Pondering"),
        ("tool", "Read", "web/index.html", "Read 46 lines", 0.4),
        ("think", 0.3, "Pondering"),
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
        ("think", 0.4, "Simmering"),
        ("say", 'Added GET /version: it answers {"version": "1.2.0"}.'),
        ("done", "Brewed for 14s"),
    ],
    "scratch": [
        ("think", 0.8, "Pondering"),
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
