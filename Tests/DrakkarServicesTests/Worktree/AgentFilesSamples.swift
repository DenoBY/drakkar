import Foundation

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
