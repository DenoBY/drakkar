"""Tests of Scripts/migrate_data_to_remote_mode.py on copies of main-data/, a data folder as main writes it.

main-data/ holds state.json of format 3 (the sample of the app's own tests of format 3, plus a project under a path
with a space and an accent, and one that does not read), backlogs of version 1 (the samples of the host's storage
tests, an empty one, and one of the edge cases the app reads), Review notes and settings, which stay as they are.

Run with run.sh; every test works in a temporary folder of its own.
"""

import contextlib
import importlib.util
import io
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "..", "migrate_data_to_remote_mode.py")
SAMPLE = os.path.join(HERE, "main-data")

spec = importlib.util.spec_from_file_location("migrate", SCRIPT)
migrate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(migrate)

# The ids the app gives these projects, as `ProjectID(firstOpenedAt:)` printed them.
PROJECT_IDS = {
    "file:///Users/dev/Projects/sundial/": "4BF56343-3BA6-896F-931B-D3202DD16BBE",
    "file:///Users/dev/notes/": "4EE7A27F-54BA-8491-BA80-F63F20CFE519",
    "file:///Users/dev/Projects/stack/": "3E7C35E7-6629-8A23-8FFE-1F0D13829398",
    "file:///Users/dev/My%20Projects/caf%C3%A9/": "AF126BF4-9BD7-8D25-92A0-C52521E45B17",
}
SUNDIAL = "2508b95286c21963.json"
NOTES = "5ec09afbffd8b6b7.json"
STACK = "4e1e5ad605c00e00.json"
CAFE = "37dd13d2fad50649.json"


def contents(folder):
    """Every regular file under `folder` with its bytes and permissions, by its path inside it."""
    files = {}
    for root, _, names in os.walk(folder):
        for name in names:
            path = os.path.join(root, name)
            if os.path.isfile(path) and not os.path.islink(path):
                with open(path, "rb") as file:
                    files[os.path.relpath(path, folder)] = (file.read(), os.stat(path).st_mode & 0o777)
    return files


def backlog_view(content):
    """The tasks and next number a backlog of version 2 shows, as `BacklogReplica.view` makes them."""
    records = content["replica"]["replica"]["records"]
    live, highest = [], 0
    for record, fields in records.items():
        if record == "":
            continue
        highest = max(highest, fields["number"]["value"])
        if fields.get("removed", {}).get("value") is True:
            continue
        task = {key: fields[key]["value"] for key in ("number", "title", "body", "projects", "createdAt")}
        if fields["label"]["value"] is not None:
            task["label"] = fields["label"]["value"]
        task.update(fields["state"]["value"])
        live.append((fields["order"]["value"], record, task))
    kept = [field["value"] for name, field in records.get("", {}).items() if name.startswith("nextNumber")]
    next_number = max(max(kept, default=1), highest + 1)
    return [task for _, _, task in sorted(live, key=lambda entry: entry[:2])], next_number


class MigrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.mkdtemp(prefix="migrate-test-")
        self.addCleanup(shutil.rmtree, self.temp, True)
        self.addCleanup(subprocess.run, ["chmod", "-R", "u+w", self.temp])
        self.folder = os.path.join(self.temp, "Drakkar")
        shutil.copytree(SAMPLE, self.folder)
        # Git keeps no permissions: the app writes these 0600.
        for name in ("backlog", "review-notes"):
            for file in os.listdir(os.path.join(self.folder, name)):
                os.chmod(os.path.join(self.folder, name, file), 0o600)
        self.original = contents(self.folder)
        os.environ[migrate.PROCESS_NAMES_VARIABLE] = "no-such-program-of-the-migration-tests"

    def run_script(self, *arguments):
        output, errors = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            code = migrate.main([*arguments, self.folder])
        return code, output.getvalue(), errors.getvalue()

    def siblings(self):
        return sorted(name for name in os.listdir(self.temp) if name != "Drakkar")

    def read(self, *path):
        with open(os.path.join(self.folder, *path), encoding="utf-8") as file:
            return json.load(file)

    def test_copies_the_folder_whole_before_it_converts(self):
        code, output, _ = self.run_script()
        self.assertEqual(code, 0)
        [backup] = self.siblings()
        self.assertTrue(backup.startswith("Drakkar backup before remote-mode "))
        self.assertEqual(contents(os.path.join(self.temp, backup)), self.original)
        self.assertIn("Backup: " + os.path.join(self.temp, backup), output)
        self.assertIn("rm -rf '{}' && mv '{}' '{}'".format(self.folder, os.path.join(self.temp, backup), self.folder), output)

    def test_state_takes_format_four_with_the_ids_the_app_gives(self):
        before = self.read("state.json")
        self.run_script()
        after = self.read("state.json")
        self.assertEqual(after["version"], 4)
        ids = {project["root"]: project.get("id") for project in after["projects"] if isinstance(project["root"], str)}
        self.assertEqual(ids, PROJECT_IDS)
        # Nothing else changes: the project that does not read keeps what it had.
        for project in after["projects"]:
            project.pop("id", None)
        after["version"] = before["version"]
        self.assertEqual(after, before)

    def test_an_id_a_project_has_stays(self):
        state = self.read("state.json")
        state["projects"][0]["id"] = "0f1e2d3c-4b5a-4978-8695-a4b3c2d1e0f1"
        state["projects"][1]["id"] = "not an id"
        with open(os.path.join(self.folder, "state.json"), "w", encoding="utf-8") as file:
            json.dump(state, file)
        self.run_script()
        projects = self.read("state.json")["projects"]
        self.assertEqual(projects[0]["id"], "0f1e2d3c-4b5a-4978-8695-a4b3c2d1e0f1")
        self.assertEqual(projects[1]["id"], PROJECT_IDS[projects[1]["root"]])

    def test_backlogs_become_replicas_holding_the_same_tasks(self):
        self.run_script()
        sundial = self.read("backlog", SUNDIAL)
        self.assertEqual(sundial["version"], 2)
        self.assertEqual(sundial["root"], "/Users/dev/Projects/sundial")
        self.assertEqual(sorted(sundial), ["replica", "root", "version"])
        tasks, next_number = backlog_view(sundial)
        old = self.original["backlog/" + SUNDIAL][0]
        self.assertEqual(tasks, json.loads(old)["tasks"])
        self.assertEqual(next_number, 4)
        # One replica's writes, one clock: each field a moment of its own, the next number last.
        replica = sundial["replica"]["replica"]
        node = replica["clock"]["node"]
        self.assertEqual(replica["clock"]["counter"], 16)
        self.assertEqual(replica["position"]["latest"], {node: replica["clock"]})
        self.assertEqual(replica["records"][""]["nextNumber." + node]["value"], 4)
        self.assertEqual(os.stat(os.path.join(self.folder, "backlog", SUNDIAL)).st_mode & 0o777, 0o600)

    def test_a_backlog_keeps_what_the_app_reads_of_it_and_drops_what_it_does_not(self):
        self.run_script()
        tasks, next_number = backlog_view(self.read("backlog", NOTES))
        self.assertEqual([task["number"] for task in tasks], [3, 5, 7])
        self.assertEqual(next_number, 8)
        self.assertEqual(self.read("backlog", NOTES)["root"], "")
        self.assertNotIn("label", tasks[1])
        self.assertNotIn("link", tasks[2])
        self.assertEqual(tasks[0]["body"], "")
        tasks, next_number = backlog_view(self.read("backlog", CAFE))
        self.assertEqual([task["number"] for task in tasks], [9, 4, 10])
        self.assertEqual(next_number, 12)
        self.assertEqual(tasks[0]["deletion"]["batch"], "0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F1")
        self.assertEqual(tasks[0]["createdAt"], 800000001.5)
        self.assertEqual(tasks[1]["link"], {"mainSession": {"paneID": "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"}})
        self.assertEqual(tasks[2]["body"], "")
        self.assertNotIn("link", tasks[2])
        self.assertNotIn("deletion", tasks[2])

    def test_an_empty_backlog_becomes_an_unused_replica(self):
        self.run_script()
        stack = self.read("backlog", STACK)
        self.assertEqual(stack["version"], 2)
        self.assertEqual(stack["replica"]["replica"]["records"], {})
        self.assertEqual(stack["replica"]["replica"]["position"], {"latest": {}})

    def test_files_main_writes_as_remote_mode_reads_them_stay_as_they_are(self):
        self.run_script()
        after = contents(self.folder)
        for name in ("settings.json", "review-notes/" + SUNDIAL):
            self.assertEqual(after[name], self.original[name])

    def test_a_second_run_changes_nothing_and_makes_no_backup(self):
        self.run_script()
        converted = contents(self.folder)
        siblings = self.siblings()
        code, output, _ = self.run_script()
        self.assertEqual(code, 0)
        self.assertIn("Nothing to convert", output)
        self.assertEqual(contents(self.folder), converted)
        self.assertEqual(self.siblings(), siblings)

    def test_a_dry_run_changes_nothing(self):
        code, output, _ = self.run_script("--dry-run")
        self.assertEqual(code, 0)
        self.assertIn("state.json: format 3 → 4", output)
        self.assertIn("backlog/{}: version 1 → 2".format(SUNDIAL), output)
        self.assertEqual(contents(self.folder), self.original)
        self.assertEqual(self.siblings(), [])

    def test_refuses_while_drakkar_runs(self):
        program = subprocess.Popen(["sleep", "60"])
        self.addCleanup(program.wait)
        self.addCleanup(program.kill)
        os.environ[migrate.PROCESS_NAMES_VARIABLE] = "sleep"
        code, _, errors = self.run_script()
        self.assertEqual(code, 1)
        self.assertIn("sleep is running. Quit Drakkar", errors)
        self.assertEqual(contents(self.folder), self.original)
        self.assertEqual(self.siblings(), [])

    def test_refuses_when_the_backup_cannot_be_made(self):
        os.chmod(self.temp, 0o555)
        code, _, errors = self.run_script()
        os.chmod(self.temp, 0o755)
        self.assertEqual(code, 1)
        self.assertIn("The backup could not be made", errors)
        self.assertEqual(contents(self.folder), self.original)
        self.assertEqual(self.siblings(), [])

    def test_never_writes_over_a_backup(self):
        stamp = "2026-01-01 00.00.00"
        backup = os.path.join(self.temp, "Drakkar backup before remote-mode " + stamp)
        os.mkdir(backup)
        real = migrate.datetime.datetime

        class Frozen(real):
            @classmethod
            def now(cls, tz=None):
                return real(2026, 1, 1)

        migrate.datetime.datetime = Frozen
        try:
            code, _, errors = self.run_script()
        finally:
            migrate.datetime.datetime = real
        self.assertEqual(code, 1)
        self.assertIn("already exists", errors)
        self.assertEqual(os.listdir(backup), [])
        self.assertEqual(contents(self.folder), self.original)

    def test_the_socket_of_a_drakkar_that_ran_is_left_out_of_the_backup(self):
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(os.path.join(self.folder, "instance.sock"))
        code, _, _ = self.run_script()
        self.assertEqual(code, 0)
        [backup] = self.siblings()
        self.assertEqual(contents(os.path.join(self.temp, backup)), self.original)
        self.assertFalse(os.path.exists(os.path.join(self.temp, backup, "instance.sock")))

    def test_files_it_does_not_convert_are_named_and_left_as_they_are(self):
        backlogs = os.path.join(self.folder, "backlog")
        with open(os.path.join(backlogs, "00000000000000aa.json"), "w") as file:
            file.write("{")
        with open(os.path.join(backlogs, "00000000000000bb.json"), "w") as file:
            file.write('{"version": 9}')
        shutil.copy(os.path.join(backlogs, SUNDIAL), os.path.join(backlogs, "2508b95286c21963.v1.json"))
        with open(os.path.join(self.folder, "machines.v1.json"), "w") as file:
            file.write("{}")
        os.mkdir(os.path.join(self.temp, "Drakkar backup before format 4"))
        before = contents(self.folder)
        code, output, _ = self.run_script()
        self.assertEqual(code, 0)
        after = contents(self.folder)
        for name in ("00000000000000aa.json", "00000000000000bb.json", "2508b95286c21963.v1.json"):
            self.assertEqual(after["backlog/" + name], before["backlog/" + name])
        self.assertIn("backlog/00000000000000aa.json does not read: left as it is", output)
        self.assertIn("backlog/00000000000000bb.json is of version 9", output)
        self.assertIn("backlog/2508b95286c21963.v1.json: the copy an earlier remote-mode build kept", output)
        self.assertIn("machines.v1.json: the copy an earlier remote-mode build kept", output)
        self.assertIn("Drakkar backup before format 4", output)

    def test_a_state_of_a_newer_format_is_left_as_it_is(self):
        with open(os.path.join(self.folder, "state.json"), "w") as file:
            file.write('{"version": 5, "projects": []}')
        os.remove(os.path.join(self.folder, "backlog", SUNDIAL))
        for name in (NOTES, STACK, CAFE):
            os.remove(os.path.join(self.folder, "backlog", name))
        code, output, _ = self.run_script()
        self.assertEqual(code, 0)
        self.assertIn("Nothing to convert", output)
        self.assertIn("state.json is of format 5", output)
        self.assertEqual(self.read("state.json"), {"version": 5, "projects": []})


if __name__ == "__main__":
    unittest.main()
