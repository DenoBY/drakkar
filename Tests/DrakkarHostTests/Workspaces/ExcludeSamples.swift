/// `info/exclude` as Drakkar found it and as the app's edits left it, by original and edit; `nil` for no file.
///
/// The edits keep `.drakkar/workspace/` out of git and share it again, drop Drakkar's own line, leave out the folder
/// of workspaces inside the repository, a path ignored on this Mac, the agents' copy folders and the folders a teardown
/// sets aside. `reads` tells, for each original, whether it keeps the folder out and whether by a line of the user's
/// own. The host edits and reads the same.
enum ExcludeSamples {
    static let originals: [String: String?] = [
        "missing": nil,
        "template":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n",
        "ownLine": "/.drakkar\n/.worktrees\n",
        "drakkarLine": "/.drakkar/workspace/\n.claude/worktrees/  \n",
        "noNewline": "build",
        "crlf": "a\r\nb\r\n",
        "blankTail": "x\n\n\n",
    ]

    static let changed: [String: String?] = [
        "missing.keep": "/.drakkar/workspace/\n",
        "missing.share": nil,
        "missing.removeDrakkarLine": nil,
        "missing.folder": "/.worktrees/\n",
        "missing.slashedFolder": "/wt/\n",
        "missing.path": "/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "missing.hashPath": "/\\#notes!\n",
        "missing.agentCopies": "/.claude/worktrees/\n",
        "missing.setAside": "/.drakkar.kept*/\n",
        "template.keep":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/.drakkar/workspace/\n",
        "template.share":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n",
        "template.removeDrakkarLine":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n",
        "template.folder":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/.worktrees/\n",
        "template.slashedFolder":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/wt/\n",
        "template.path":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "template.hashPath":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/\\#notes!\n",
        "template.agentCopies":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/.claude/worktrees/\n",
        "template.setAside":
            "# git ls-files --others --exclude-from=.git/info/exclude\n"
            + "# Lines that start with '#' are comments.\n"
            + "*.log\n"
            + "/.drakkar.kept*/\n",
        "ownLine.keep": "/.drakkar\n/.worktrees\n",
        "ownLine.share": "/.worktrees\n",
        "ownLine.removeDrakkarLine": "/.drakkar\n/.worktrees\n",
        "ownLine.folder": "/.drakkar\n/.worktrees\n",
        "ownLine.slashedFolder": "/.drakkar\n/.worktrees\n/wt/\n",
        "ownLine.path": "/.drakkar\n/.worktrees\n/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "ownLine.hashPath": "/.drakkar\n/.worktrees\n/\\#notes!\n",
        "ownLine.agentCopies": "/.drakkar\n/.worktrees\n/.claude/worktrees/\n",
        "ownLine.setAside": "/.drakkar\n/.worktrees\n/.drakkar.kept*/\n",
        "drakkarLine.keep": "/.drakkar/workspace/\n.claude/worktrees/  \n",
        "drakkarLine.share": ".claude/worktrees/  \n",
        "drakkarLine.removeDrakkarLine": ".claude/worktrees/  \n",
        "drakkarLine.folder": "/.drakkar/workspace/\n.claude/worktrees/  \n/.worktrees/\n",
        "drakkarLine.slashedFolder": "/.drakkar/workspace/\n.claude/worktrees/  \n/wt/\n",
        "drakkarLine.path": "/.drakkar/workspace/\n.claude/worktrees/  \n/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "drakkarLine.hashPath": "/.drakkar/workspace/\n.claude/worktrees/  \n/\\#notes!\n",
        "drakkarLine.agentCopies": "/.drakkar/workspace/\n.claude/worktrees/  \n",
        "drakkarLine.setAside": "/.drakkar/workspace/\n.claude/worktrees/  \n/.drakkar.kept*/\n",
        "noNewline.keep": "build\n/.drakkar/workspace/\n",
        "noNewline.share": "build",
        "noNewline.removeDrakkarLine": "build",
        "noNewline.folder": "build\n/.worktrees/\n",
        "noNewline.slashedFolder": "build\n/wt/\n",
        "noNewline.path": "build\n/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "noNewline.hashPath": "build\n/\\#notes!\n",
        "noNewline.agentCopies": "build\n/.claude/worktrees/\n",
        "noNewline.setAside": "build\n/.drakkar.kept*/\n",
        "crlf.keep": "a\nb\n/.drakkar/workspace/\n",
        "crlf.share": "a\r\nb\r\n",
        "crlf.removeDrakkarLine": "a\r\nb\r\n",
        "crlf.folder": "a\nb\n/.worktrees/\n",
        "crlf.slashedFolder": "a\nb\n/wt/\n",
        "crlf.path": "a\nb\n/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "crlf.hashPath": "a\nb\n/\\#notes!\n",
        "crlf.agentCopies": "a\nb\n/.claude/worktrees/\n",
        "crlf.setAside": "a\nb\n/.drakkar.kept*/\n",
        "blankTail.keep": "x\n/.drakkar/workspace/\n",
        "blankTail.share": "x\n\n\n",
        "blankTail.removeDrakkarLine": "x\n\n\n",
        "blankTail.folder": "x\n/.worktrees/\n",
        "blankTail.slashedFolder": "x\n/wt/\n",
        "blankTail.path": "x\n/app/\\[slug]/x\\*.local.ts\\ \\ \n",
        "blankTail.hashPath": "x\n/\\#notes!\n",
        "blankTail.agentCopies": "x\n/.claude/worktrees/\n",
        "blankTail.setAside": "x\n/.drakkar.kept*/\n",
    ]

    static let reads: [String: [Bool]] = [
        "missing": [false, false],
        "template": [false, false],
        "ownLine": [true, true],
        "drakkarLine": [true, false],
        "noNewline": [false, false],
        "crlf": [false, false],
        "blankTail": [false, false],
    ]
}
