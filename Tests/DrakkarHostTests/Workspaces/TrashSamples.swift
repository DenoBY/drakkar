import DrakkarModel
import Foundation

/// The trash of deleted workspaces as the app wrote it before the host kept it: a record, its mark in git's entry and
/// the folders of its entry, the record once its teardown failed, and the ledger of readied teardowns (SEC-4) after
/// the record's teardown was kept and then forgotten.
///
/// `$ROOT` stands for the folder the sample trash lies in; the ledger's record lies at `/drakkar-sample`. The host
/// writes and reads the same from the same steps.
enum TrashSamples {
    /// The folder of the sample record's paths in ``ledgerKept`` and ``recordFailed``.
    static let ledgerRoot = "/drakkar-sample"

    /// The sample record, its paths under `root`; `failedTeardown` gives ``recordFailed``.
    static func record(root: String) -> TrashedWorktree {
        TrashedWorktree(
            entry: "ab12cd34",
            originalPath: "\(root)/root/repo-1a2b3c/login-form/",
            trashFolder: "\(root)/root/.trash/",
            projectRoot: "\(root)/repo/",
            commonDir: "\(root)/repo/.git/",
            gitdirID: "login-form",
            branch: "feature/login-form",
            branchTip: "0123456789abcdef0123456789abcdef01234567",
            deleteBranch: .merged,
            mergedInto: "main",
            branchCheckFolder: "\(root)/repo/",
            deletedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
            batch: UUID(uuidString: "6F1C2D3E-4B5A-4978-8A9B-0C1D2E3F4A5B") ?? UUID(),
            sequence: 1,
            teardown: TrashedWorktree.Teardown(
                command: "make down && ./x \"q\"",
                environment: ["PORT": "41000", "DRAKKAR_WORKSPACE": "login-form", "PATH_LIKE": "/a/b:/c"],
                approvedFiles: [".drakkar/workspace/teardown.sh": "abc"],
                workspace: "login-form"
            )
        )
    }

    /// The failed run of ``recordFailed``.
    static let failedTeardown = WorkspaceCommandRun(
        .finished(ProcessResult(status: 2, stdout: Data("down\n".utf8))),
        command: "make down",
        started: Date(timeIntervalSinceReferenceDate: 800_000_100.5),
        duration: .milliseconds(1500)
    )

    static let recordPut = #"""
        {
          "batch" : "6F1C2D3E-4B5A-4978-8A9B-0C1D2E3F4A5B",
          "branch" : "feature/login-form",
          "branchCheckFolder" : "$ROOT/repo/",
          "branchTip" : "0123456789abcdef0123456789abcdef01234567",
          "commonDir" : "$ROOT/repo/.git/",
          "deleteBranch" : "merged",
          "deletedAt" : "2026-05-09T06:13:20Z",
          "entry" : "ab12cd34",
          "gitdirID" : "login-form",
          "mergedInto" : "main",
          "originalPath" : "$ROOT/root/repo-1a2b3c/login-form/",
          "projectRoot" : "$ROOT/repo/",
          "sequence" : 1,
          "teardown" : {
            "approvedFiles" : {
              ".drakkar/workspace/teardown.sh" : "abc"
            },
            "command" : "make down && ./x \"q\"",
            "environment" : {
              "DRAKKAR_WORKSPACE" : "login-form",
              "PATH_LIKE" : "/a/b:/c",
              "PORT" : "41000"
            },
            "workspace" : "login-form"
          },
          "trashFolder" : "$ROOT/root/.trash/",
          "version" : 2
        }
        """#

    /// The mark in git's entry of the trashed worktree: the record's path, no newline.
    static let mark = "$ROOT/root/.trash/ab12cd34.json"

    /// What the trash folder holds after the put, sorted.
    static let trashTree = ["ab12cd34", "ab12cd34.json", "ab12cd34/login-form", "ab12cd34/login-form/file.txt"]

    /// The record after its teardown failed at the purge.
    static let recordFailed = #"""
        {
          "batch" : "6F1C2D3E-4B5A-4978-8A9B-0C1D2E3F4A5B",
          "branch" : "feature/login-form",
          "branchCheckFolder" : "/drakkar-sample/repo/",
          "branchTip" : "0123456789abcdef0123456789abcdef01234567",
          "commonDir" : "/drakkar-sample/repo/.git/",
          "deleteBranch" : "merged",
          "deletedAt" : "2026-05-09T06:13:20Z",
          "entry" : "ab12cd34",
          "failedTeardown" : {
            "command" : "make down",
            "duration" : 1.5,
            "isOutputCut" : false,
            "output" : "down",
            "result" : {
              "failed" : {
                "status" : 2
              }
            },
            "started" : "2026-05-09T06:15:00Z"
          },
          "gitdirID" : "login-form",
          "mergedInto" : "main",
          "originalPath" : "/drakkar-sample/root/repo-1a2b3c/login-form/",
          "projectRoot" : "/drakkar-sample/repo/",
          "sequence" : 1,
          "teardown" : {
            "approvedFiles" : {
              ".drakkar/workspace/teardown.sh" : "abc"
            },
            "command" : "make down && ./x \"q\"",
            "environment" : {
              "DRAKKAR_WORKSPACE" : "login-form",
              "PATH_LIKE" : "/a/b:/c",
              "PORT" : "41000"
            },
            "workspace" : "login-form"
          },
          "trashFolder" : "/drakkar-sample/root/.trash/",
          "version" : 2
        }
        """#

    /// `trash-teardowns.json` once the record's teardown is kept.
    static let ledgerKept = #"""
        {
          "/drakkar-sample/root/.trash/ab12cd34.json" : "cb919b42552be0e1da0ab68b110bc9bfd64b40ad8e6e30114680f7bf3abc42ae"
        }
        """#

    /// `trash-teardowns.json` once it is forgotten.
    static let ledgerForgot = #"""
        {

        }
        """#
}

/// A workspace's synced files as the app's sync left them after its branch was merged into main: an edit of the
/// workspace joined with one of main's, a file only the workspace added, a file both changed left as a conflict, and
/// main's own edit of a file the workspace did not touch.
///
/// `$BASE` stands for the main checkout's real path, `$MAIN` for its tip after the merge, which is the workspace's.
enum AgentFilesSamples {
    static let skill = ".claude/skills/build/SKILL.md"
    static let lines = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n"

    /// `state.json` after the carry.
    static let state = #"""
        {
          "agent" : "claude",
          "base" : "$BASE",
          "baseTip" : "$MAIN",
          "conflicts" : [
            {
              "direction" : "toBase",
              "path" : "CLAUDE.md",
              "reason" : "bothChanged"
            }
          ],
          "copyTip" : "$MAIN",
          "marked" : [

          ],
          "roots" : [
            "CLAUDE.md",
            ".claude"
          ],
          "skipped" : {

          },
          "version" : 1
        }
        """#

    /// The files of the main checkout after the carry.
    static let base: [String: String] = [
        skill: "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n",
        "CLAUDE.md": "Base rules\n",
        ".claude/agents/new.md": "new agent\n",
        ".claude/agents/reviewer.md": "reviewer v2\n",
    ]

    /// The snapshot after the carry: what both sides agree on.
    static let snapshot: [String: String] = [
        ".claude/agents/new.md": "new agent\n",
        ".claude/agents/reviewer.md": "reviewer\n",
        skill: "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n",
        "CLAUDE.md": "Project rules\n",
    ]
}
