// swift-format-ignore-file
// swiftlint:disable all

/// The files every `claude` of this Mac starts with, as Drakkar wrote them for one endpoint and support folder while
/// their writing lived in `DrakkarServices` (``HookFileSamplesTests``): moving it elsewhere must keep every byte.
enum HookFileSamples {
    /// `claude-hooks.json`.
    static let settings = ###"""
{
  "hooks" : {
    "Elicitation" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "ElicitationResult" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "PermissionRequest" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          },
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 86400,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/ask"
          }
        ]
      }
    ],
    "PostToolUse" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "PostToolUseFailure" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "PreToolUse" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "SessionEnd" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "SessionStart" : [
      {
        "hooks" : [
          {
            "command" : "[ -n \"${DRAKKAR_HOOK_URL}\" ] || exit 0\ncurl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \"${DRAKKAR_HOOK_URL}\" 2>/dev/null 3<<DRAKKAR_HEADERS\nheader = \"X-Drakkar-Token: ${DRAKKAR_TOKEN}\"\nheader = \"X-Drakkar-Agent: ${DRAKKAR_AGENT_ID}\"\nDRAKKAR_HEADERS\nexit 0",
            "timeout" : 5,
            "type" : "command"
          }
        ]
      }
    ],
    "Stop" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          },
          {
            "async" : true,
            "asyncRewake" : true,
            "command" : "[ -n \"${DRAKKAR_HOOK_URL}\" ] || exit 0\nreports=$(curl -s -f -m 86430 -X POST -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \"${DRAKKAR_HOOK_URL%/hook}/reports\" 2>/dev/null 3<<DRAKKAR_HEADERS\nheader = \"X-Drakkar-Token: ${DRAKKAR_TOKEN}\"\nheader = \"X-Drakkar-Agent: ${DRAKKAR_AGENT_ID}\"\nDRAKKAR_HEADERS\n) || exit 0\n[ -n \"$reports\" ] || exit 0\nprintf '%s\\n' \"$reports\" >&2\nexit 2",
            "timeout" : 86460,
            "type" : "command"
          }
        ]
      }
    ],
    "StopFailure" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "SubagentStart" : [
      {
        "hooks" : [
          {
            "command" : "[ -n \"${DRAKKAR_HOOK_URL}\" ] || exit 0\ncurl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \"${DRAKKAR_HOOK_URL}\" 2>/dev/null 3<<DRAKKAR_HEADERS\nheader = \"X-Drakkar-Token: ${DRAKKAR_TOKEN}\"\nheader = \"X-Drakkar-Agent: ${DRAKKAR_AGENT_ID}\"\nDRAKKAR_HEADERS\nexit 0",
            "timeout" : 5,
            "type" : "command"
          }
        ]
      }
    ],
    "SubagentStop" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "UserPromptSubmit" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "WorktreeCreate" : [
      {
        "hooks" : [
          {
            "command" : "'/Users/someone/Library/Application Support/Drakkar/hooks/worktree-create'",
            "timeout" : 600,
            "type" : "command"
          }
        ]
      }
    ],
    "WorktreeRemove" : [
      {
        "hooks" : [
          {
            "command" : "'/Users/someone/Library/Application Support/Drakkar/hooks/worktree-remove'",
            "timeout" : 120,
            "type" : "command"
          }
        ]
      }
    ]
  },
  "permissions" : {
    "allow" : [
      "mcp__drakkar"
    ]
  },
  "statusLine" : {
    "command" : "'/Users/someone/Library/Application Support/Drakkar/hooks/statusline'",
    "type" : "command"
  },
  "worktree" : {
    "baseRef" : "head"
  }
}
"""###

    /// `claude-hooks-clean.json`.
    static let cleanSettings = ###"""
{
  "hooks" : {
    "Elicitation" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "ElicitationResult" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "PermissionRequest" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          },
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 86400,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/ask"
          }
        ]
      }
    ],
    "PostToolUse" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "PostToolUseFailure" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "PreToolUse" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "SessionEnd" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "SessionStart" : [
      {
        "hooks" : [
          {
            "command" : "[ -n \"${DRAKKAR_HOOK_URL}\" ] || exit 0\ncurl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \"${DRAKKAR_HOOK_URL}\" 2>/dev/null 3<<DRAKKAR_HEADERS\nheader = \"X-Drakkar-Token: ${DRAKKAR_TOKEN}\"\nheader = \"X-Drakkar-Agent: ${DRAKKAR_AGENT_ID}\"\nDRAKKAR_HEADERS\nexit 0",
            "timeout" : 5,
            "type" : "command"
          }
        ]
      }
    ],
    "Stop" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "StopFailure" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "SubagentStart" : [
      {
        "hooks" : [
          {
            "command" : "[ -n \"${DRAKKAR_HOOK_URL}\" ] || exit 0\ncurl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \"${DRAKKAR_HOOK_URL}\" 2>/dev/null 3<<DRAKKAR_HEADERS\nheader = \"X-Drakkar-Token: ${DRAKKAR_TOKEN}\"\nheader = \"X-Drakkar-Agent: ${DRAKKAR_AGENT_ID}\"\nDRAKKAR_HEADERS\nexit 0",
            "timeout" : 5,
            "type" : "command"
          }
        ]
      }
    ],
    "SubagentStop" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ],
    "UserPromptSubmit" : [
      {
        "hooks" : [
          {
            "allowedEnvVars" : [
              "DRAKKAR_TOKEN",
              "DRAKKAR_AGENT_ID"
            ],
            "headers" : {
              "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
              "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
            },
            "timeout" : 5,
            "type" : "http",
            "url" : "http://127.0.0.1:41234/hook"
          }
        ]
      }
    ]
  },
  "statusLine" : {
    "command" : "'/Users/someone/Library/Application Support/Drakkar/hooks/statusline'",
    "type" : "command"
  }
}
"""###

    /// `claude-mcp.json`.
    static let mcpConfig = ###"""
{
  "mcpServers" : {
    "drakkar" : {
      "headers" : {
        "X-Drakkar-Agent" : "${DRAKKAR_AGENT_ID}",
        "X-Drakkar-Agent-Kind" : "claude",
        "X-Drakkar-Token" : "${DRAKKAR_TOKEN}"
      },
      "timeout" : 1800000,
      "type" : "http",
      "url" : "http://127.0.0.1:41234/mcp"
    }
  }
}
"""###

    /// `statusline`.
    static let statusLine = ###"""
#!/bin/sh
# Drakkar's statusLine for claude, written on every launch: the input goes to Drakkar's status bar,
# and the statusLine of your Claude Code settings, read on every update, runs under the prompt.
[ -z "${DRAKKAR_STATUS_LINE_NESTED-}" ] || exit 0
input=$(cat)
own=$(/usr/bin/plutil -extract statusLine.command raw -o - \
  "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null) || own=

post() {
  [ -n "${DRAKKAR_HOOK_URL-}" ] || return 1
  printf '%s' "$input" | curl -s -f --connect-timeout 1 -m 2 -X POST -H 'Content-Type: application/json' \
    -K /dev/fd/3 --data-binary @- "${DRAKKAR_HOOK_URL%/*}/statusline" 2>/dev/null 3<<DRAKKAR_HEADERS
header = "X-Drakkar-Token: ${DRAKKAR_TOKEN-}"
header = "X-Drakkar-Agent: ${DRAKKAR_AGENT_ID-}"
DRAKKAR_HEADERS
}

post >/dev/null 2>&1 &
if [ -n "$own" ]; then
  DRAKKAR_STATUS_LINE_NESTED=1
  export DRAKKAR_STATUS_LINE_NESTED
  printf '%s\n' "$input" | /bin/sh -c "$own"
fi
exit 0
"""###

    /// `worktree-create`.
    static let worktreeCreate = ###"""
#!/bin/sh
# Drakkar's WorktreeCreate hook, written on every launch. Claude Code reads the copy's path from
# the last line of stdout, so everything else goes to stderr.
LC_ALL=C
input=$(cat)

field() {
  printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null
}

fail() {
  printf 'drakkar worktree-create: %s\n' "$1" >&2
  exit 1
}

json() {
  printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
}

name=$(field name)
cwd=$(field cwd)
session=$(field session_id)
# The original name, minus control characters, for the marker; the safe one for folder and branch.
original=$(printf '%s' "$name" | LC_ALL=C tr -d '\000-\037\177')
safe=$(printf '%s' "$name" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-' | LC_ALL=C tr -s '.-' \
  | sed -e 's/^[.-]*//' | cut -c1-80 | sed -e 's/[.-]*$//' -e 's/\.lock$/-lock/')
if [ -z "$safe" ]; then
  safe=wt-$(date +%s)
fi
if [ -z "$original" ]; then
  original=$safe
fi
case $session in
  *[!A-Za-z0-9-]*) session= ;;
esac
# The Drakkar that wrote this script: its support folder holds the hooks folder.
instance=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd -P) || instance=
pane=${DRAKKAR_AGENT_ID-}
case $pane in
  *[!A-Za-z0-9-]*) pane= ;;
esac
case $cwd in
  /*) ;;
  *) fail "no working directory" ;;
esac
case $cwd in
  *[[:cntrl:]]*) fail "unsupported working directory" ;;
esac

folder=${DRAKKAR_AGENT_WORKTREES-}
case $folder in
  /*) ;;
  *) folder= ;;
esac
case $folder in
  *[[:cntrl:]]*) folder= ;;
esac
group_id=

# Reads the checkout in $1 the copy is made from: its top, main checkout and branch, and for a copy
# made in another agent's copy the workspace that one belongs to, as it may go first. Fails with 1
# outside a work tree, 2 without commits, 3 without a git directory.
read_parent() {
  top=$(git -C "$1" rev-parse --show-toplevel) || return 1
  git -C "$top" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null || return 2
  common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir) || return 3
  main=$(dirname "$common")
  parent_branch=$(git -C "$top" symbolic-ref --short --quiet HEAD) || parent_branch=
  root=
  top_marker=$(git -C "$top" rev-parse --absolute-git-dir 2>/dev/null)/drakkar.json
  if [ "$(/usr/bin/plutil -extract createdBy raw -o - "$top_marker" 2>/dev/null)" = subagent ]; then
    root=$(/usr/bin/plutil -extract root raw -o - "$top_marker" 2>/dev/null) \
      || root=$(/usr/bin/plutil -extract parent raw -o - "$top_marker" 2>/dev/null) || root=
  fi
}

# The original name the copy at $1 was made for, from its marker.
owner() {
  owner_gitdir=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  /usr/bin/plutil -extract agentName raw -o - "$owner_gitdir/drakkar.json" 2>/dev/null
}

# Picks the folder in $1 and the branch with prefix $2: the copy of the same original name is
# reused; a folder or branch of anything else gets -2, -3...
place() {
  n=1
  while [ "$n" -le 100 ]; do
    if [ "$n" -eq 1 ]; then
      final=$safe
    else
      final=$safe-$n
    fi
    path=$1/$final
    branch=$2$final
    if [ -e "$path/.git" ]; then
      if [ "$(owner "$path")" = "$original" ]; then
        reuse=1
        return 0
      fi
    elif [ ! -e "$path" ] && ! git -C "$top" show-ref --verify --quiet "refs/heads/$branch"; then
      reuse=
      return 0
    fi
    n=$((n + 1))
  done
  return 1
}

# Adds the copy at $path on $branch from the workspace HEAD, unless it is reused.
add() {
  if [ -n "$reuse" ]; then
    return 0
  fi
  git -C "$top" worktree add -b "$branch" "$path" HEAD >&2
}

# Leaves Drakkar's marker in the gitdir of the copy at $path. A reused copy keeps its marker but
# belongs to the claude, and the Drakkar, that ask for it now: session, pane and instance are rewritten.
mark() {
  gitdir=$(git -C "$path" rev-parse --absolute-git-dir) || return 1
  if [ -e "$gitdir/drakkar.json" ]; then
    [ -n "$reuse" ] || return 0
    cp "$gitdir/drakkar.json" "$gitdir/drakkar.json.tmp" || return 1
    if [ -n "$session" ]; then
      /usr/bin/plutil -replace sessionID -string "$session" "$gitdir/drakkar.json.tmp" || return 1
    fi
    if [ -n "$pane" ]; then
      /usr/bin/plutil -replace paneID -string "$pane" "$gitdir/drakkar.json.tmp" || return 1
    fi
    if [ -n "$instance" ]; then
      /usr/bin/plutil -replace instance -string "$instance" "$gitdir/drakkar.json.tmp" || return 1
    fi
    mv -f "$gitdir/drakkar.json.tmp" "$gitdir/drakkar.json"
    return
  fi
  start=$(git -C "$path" rev-parse --verify --quiet HEAD) || return 1
  id=$(/usr/bin/uuidgen) || return 1
  {
    printf '{\n'
    printf '  "agentName" : %s,\n' "$(json "$original")"
    printf '  "base" : %s,\n' "$(json "$start")"
    printf '  "branch" : %s,\n' "$(json "$branch")"
    printf '  "createdBy" : "subagent",\n'
    if [ -n "$group_id" ]; then
      printf '  "groupID" : %s,\n' "$(json "$group_id")"
    fi
    printf '  "id" : %s,\n' "$(json "$id")"
    if [ -n "$instance" ]; then
      printf '  "instance" : %s,\n' "$(json "$instance")"
    fi
    printf '  "name" : %s,\n' "$(json "$final")"
    if [ -n "$pane" ]; then
      printf '  "paneID" : %s,\n' "$(json "$pane")"
    fi
    printf '  "parent" : %s,\n' "$(json "$top")"
    if [ -n "$parent_branch" ]; then
      printf '  "parentBranch" : %s,\n' "$(json "$parent_branch")"
    fi
    printf '  "projectRoot" : %s,\n' "$(json "$main")"
    if [ -n "$root" ]; then
      printf '  "root" : %s,\n' "$(json "$root")"
    fi
    if [ -n "$session" ]; then
      printf '  "sessionID" : %s,\n' "$(json "$session")"
    fi
    printf '  "version" : 2\n'
    printf '}\n'
  } >"$gitdir/drakkar.json.tmp" && mv -f "$gitdir/drakkar.json.tmp" "$gitdir/drakkar.json"
}

# Asks Drakkar to link the project's synced files into the copy at $path from $top and, unless the
# copy is reused, to copy its copy list. Prints nothing; fails when Drakkar did not do it, except for
# its 202 at its deadline, which comes after the links, and past curl's own: Drakkar may still be
# linking.
copy_workspace_files() {
  [ -n "${DRAKKAR_HOOK_URL-}" ] || return 1
  if [ -n "$reuse" ]; then reused=true; else reused=false; fi
  printf '{"copy":%s,"reused":%s}' "$(json "$path")" "$reused" \
    | curl -s -f --connect-timeout 1 -m 305 -X POST \
      -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \
      "${DRAKKAR_HOOK_URL%/*}/copy" >/dev/null 2>&1 3<<DRAKKAR_HEADERS
header = "X-Drakkar-Token: ${DRAKKAR_TOKEN-}"
header = "X-Drakkar-Agent: $pane"
DRAKKAR_HEADERS
  status=$?
  [ "$status" -eq 0 ] || [ "$status" -eq 28 ]
}

link_agent_files() {
  al_parent=$(cd "$1" 2>/dev/null && pwd -P) || return 0
  al_copy=$(cd "$2" 2>/dev/null && pwd -P) || return 0
  shift 2
  al_gitdir=$(git -C "$al_copy" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  al_store=$al_gitdir/drakkar-agent-files
  [ ! -e "$al_store" ] && [ ! -L "$al_store" ] || return 0
  for al_root in "$@"; do
    link_agent_root "$al_root" || printf 'drakkar worktree-create: no link for %s\n' "$al_root" >&2
  done
  return 0
}

# Links the root $1 of the copy to the parent's; succeeds when there is nothing to link.
link_agent_root() {
  al_source=$al_parent/$1
  al_link=$al_copy/$1
  [ -e "$al_source" ] || return 0
  [ ! -e "$al_link" ] && [ ! -L "$al_link" ] || return 0
  al_real=$(/usr/bin/readlink -f "$al_source") || return 1
  case $al_copy/ in
    "$al_source"/* | "$al_real"/*) return 0 ;;
  esac
  [ -z "$(git -C "$al_parent" ls-files -- ":(literal)$1")" ] || return 0
  [ -z "$(git -C "$al_copy" ls-files -- ":(literal)$1")" ] || return 0
  al_rest=$1
  al_at=$al_copy
  while :; do
    case $al_rest in
      */*) ;;
      *) break ;;
    esac
    al_at=$al_at/${al_rest%%/*}
    al_rest=${al_rest#*/}
    [ ! -L "$al_at" ] || return 1
  done
  mkdir -p "$(dirname "$al_link")" || return 1
  ln -s "$al_real" "$al_link" || return 1
  # A link git sees would be committed by `git add -A`; `.claude/` matches folders only.
  git -C "$al_copy" check-ignore -q -- "$1" && return 0
  rm -f "$al_link"
  printf 'drakkar worktree-create: no link for %s: git would see it\n' "$1" >&2
  printf '%s\0' "$1"
}

# Makes $folder and keeps Spotlight out of it: it would index thousands of duplicate files.
agents_folder() {
  [ -n "$folder" ] && mkdir -p "$folder" || return 1
  agents=$(dirname "$folder")
  [ -e "$agents/.metadata_never_index" ] || : >"$agents/.metadata_never_index"
}

# Runs $1 with each project of $projects, one a line, as its argument, globs off; stops at the first
# that fails, and fails then.
each_project() {
  ep_ifs=$IFS
  IFS='
'
  set -f
  ep_status=0
  for ep_project in $projects; do
    IFS=$ep_ifs
    "$1" "$ep_project" || {
      ep_status=1
      break
    }
  done
  set +f
  IFS=$ep_ifs
  return $ep_status
}

# Sets $source to the workspace of several repositories a subagent started in $cwd copies: the folder
# DRAKKAR_WORKSPACE_GROUP names when $cwd is inside it, or a copy of that workspace under $folder when
# $cwd is inside one. Fails for any other place.
group_source() {
  gs_group=${DRAKKAR_WORKSPACE_GROUP-}
  case $gs_group in
    /*) ;;
    *) return 1 ;;
  esac
  case $gs_group in
    *[[:cntrl:]]*) return 1 ;;
  esac
  gs_group=$(cd "$gs_group" 2>/dev/null && pwd -P) || return 1
  gs_cwd=$(cd "$cwd" 2>/dev/null && pwd -P) || return 1
  case $gs_cwd/ in
    "$gs_group"/*)
      source=$gs_group
      return 0
      ;;
  esac
  [ -n "$folder" ] || return 1
  gs_agents=$(cd "$folder" 2>/dev/null && pwd -P) || return 1
  case $gs_cwd in
    "$gs_agents"/*) ;;
    *) return 1 ;;
  esac
  gs_rest=${gs_cwd#"$gs_agents"/}
  source=$gs_agents/${gs_rest%%/*}
  group_projects
  group_id=
  each_project group_id_of
  [ -n "$group_id" ]
}

# Sets $projects to the projects of $source, one a line: `.` for the folder itself when it is a git
# work tree, then each folder on its first level that is one, links left out.
group_projects() {
  projects=
  if [ -e "$source/.git" ]; then
    projects=.
  fi
  for gp_entry in "$source"/* "$source"/.[!.]* "$source"/..?*; do
    [ -d "$gp_entry" ] && [ ! -L "$gp_entry" ] && [ -e "$gp_entry/.git" ] || continue
    gp_name=${gp_entry##*/}
    case $gp_name in
      *[[:cntrl:]]*) continue ;;
    esac
    projects="$projects${projects:+
}$gp_name"
  done
}

# Takes the workspace's id from the marker of the project $1 of $source until one has it.
group_id_of() {
  [ -z "$group_id" ] || return 0
  gi_gitdir=$(git -C "$source/$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  group_id=$(/usr/bin/plutil -extract groupID raw -o - "$gi_gitdir/drakkar.json" 2>/dev/null) || group_id=
  return 0
}

# The original name the copy of a workspace at $1 was made for, from the marker of one of its projects.
group_owner() {
  if [ -e "$1/.git" ]; then
    owner "$1"
    return
  fi
  for go_entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    [ -d "$go_entry" ] && [ ! -L "$go_entry" ] && [ -e "$go_entry/.git" ] || continue
    owner "$go_entry" && return 0
  done
  return 1
}

# Picks the folder in $folder and the branch drakkar/<name> free in every project, as place does.
group_place() {
  n=1
  while [ "$n" -le 100 ]; do
    if [ "$n" -eq 1 ]; then
      final=$safe
    else
      final=$safe-$n
    fi
    path=$folder/$final
    branch=drakkar/$final
    if [ -e "$path" ] || [ -L "$path" ]; then
      if [ "$(group_owner "$path")" = "$original" ]; then
        reuse=1
        return 0
      fi
    elif each_project branch_free; then
      reuse=
      return 0
    fi
    n=$((n + 1))
  done
  return 1
}

# True when the project $1 of $source has no branch $branch.
branch_free() {
  ! git -C "$source/$1" show-ref --verify --quiet "refs/heads/$branch"
}

# The copy of the project $1 of $source in the copy at $path.
member_copy() {
  if [ "$1" = . ]; then
    printf '%s' "$path"
  else
    printf '%s' "$path/$1"
  fi
}

# Adds the copy of the project $1 on $branch from its HEAD, noting it for take_back.
add_member() {
  git -C "$source/$1" worktree add -b "$branch" "$(member_copy "$1")" HEAD >&2 || return 1
  added="$1${added:+
}$added"
}

# Removes the copy of the project $1 the hook just added, without --force, and its branch.
take_back() {
  git -C "$source/$1" worktree remove "$(member_copy "$1")" >&2
  git -C "$source/$1" branch -D "$branch" >&2
  return 0
}

# Adds a copy of every project of $source under $path, the folder's own first, as the others go inside
# it; when one fails, those added go again, newest first, and it fails.
group_add() {
  [ -z "$reuse" ] || return 0
  added=
  if [ ! -e "$source/.git" ]; then
    mkdir "$path" || return 1
  fi
  each_project add_member && return 0
  projects=$added
  each_project take_back
  rmdir "$path" 2>/dev/null
  return 1
}

# Links into the copy at $path what the links of $source lead to, the root's files, where git does not
# see the link; and from a folder without git its own files, such as the agent files and its copies of
# the root's, so their edits land in the workspace. The projects' worktrees get copies of their own.
group_links() {
  for gl_entry in "$source"/* "$source"/.[!.]* "$source"/..?*; do
    [ -L "$gl_entry" ] || continue
    gl_link=$path/${gl_entry##*/}
    [ ! -e "$gl_link" ] && [ ! -L "$gl_link" ] || continue
    ln -s "$(/usr/bin/readlink "$gl_entry")" "$gl_link" || continue
    if [ -e "$path/.git" ] && ! git -C "$path" check-ignore -q -- "${gl_entry##*/}"; then
      /bin/rm -f "${gl_link:?}"
    fi
  done
  [ ! -e "$source/.git" ] || return 0
  for gl_entry in "$source"/* "$source"/.[!.]* "$source"/..?*; do
    gl_name=${gl_entry##*/}
    [ -e "$gl_entry" ] && [ ! -L "$gl_entry" ] || continue
    [ ! -e "$gl_entry/.git" ] && [ ! -L "$gl_entry/.git" ] || continue
    case $gl_name in
      .DS_Store | '.drakkar' | '.drakkar-notes') continue ;;
    esac
    [ ! -e "$path/$gl_name" ] && [ ! -L "$path/$gl_name" ] || continue
    ln -s "$gl_entry" "$path/$gl_name"
  done
}

# Marks the copy of the project $1 and gives it its project's files, as for a copy of one repository.
finish_member() {
  read_parent "$source/$1" || return 0
  fm_copy=$path
  path=$(member_copy "$1")
  mark || printf 'drakkar worktree-create: marker not written\n' >&2
  if ! copy_workspace_files; then
    link_agent_files "$top" "$path" 'CLAUDE.md' '.claude' 'CLAUDE.local.md' 'AGENTS.md' >/dev/null
  fi
  path=$fm_copy
  return 0
}

# A copy of a workspace of several repositories holds a copy of each of its projects: the subagent
# works on all of them, as the workspace's agent does.
if group_source; then
  group_projects
  group_id=
  each_project group_id_of
  if [ -n "$projects" ] && agents_folder && group_place && group_add; then
    group_links
    each_project finish_member
    printf '%s\n' "$path"
    exit 0
  fi
  group_id=
  printf 'drakkar worktree-create: no copy of the workspace %s\n' "$source" >&2
fi

read_parent "$cwd"
case $? in
  0) ;;
  1) fail "not in a git work tree" ;;
  2) fail "the repository has no commits" ;;
  *) fail "no git directory" ;;
esac

made=
if agents_folder; then
  place "$folder" drakkar/ && add && made=1
fi
if [ -z "$made" ]; then
  place "$main/.claude/worktrees" worktree- || fail "no free worktree name"
  add || fail "git worktree add failed"
fi
mark || printf 'drakkar worktree-create: marker not written\n' >&2
if ! copy_workspace_files; then
  link_agent_files "$top" "$path" 'CLAUDE.md' '.claude' 'CLAUDE.local.md' 'AGENTS.md' >/dev/null
fi
printf '%s\n' "$path"

"""###

    /// `worktree-remove`.
    static let worktreeRemove = ###"""
#!/bin/sh
# Drakkar's WorktreeRemove hook, written on every launch. It never fails: a copy that holds
# work stays, and Drakkar shows it.
LC_ALL=C
input=$(cat)

keep() {
  printf 'drakkar worktree-remove: %s\n' "$1" >&2
  exit 0
}

# Says why a copy stays.
say() {
  printf 'drakkar worktree-remove: %s\n' "$1" >&2
}

path=$(printf '%s' "$input" | /usr/bin/plutil -extract worktree_path raw -o - - 2>/dev/null)
case $path in
  /*) ;;
  *) keep "no worktree path" ;;
esac
[ -d "$path" ] || keep "the worktree is gone"

# One field of the copy's marker; empty when it has none.
field() {
  /usr/bin/plutil -extract "$1" raw -o - "$marker" 2>/dev/null
}

# True when the commit $1 adds nothing to the parent: it is the base or in the parent's HEAD.
held() {
  [ "$1" = "$base" ] || git -C "$parent" merge-base --is-ancestor "$1" HEAD 2>/dev/null
}

# Lists, sorted, the agent files under the folder $1 that the find tests after it match: links
# are never followed, the entries never carried are left out. Fails when find does.
agent_files_in() (
  cd "$1" 2>/dev/null || exit 0
  shift
  # One root a line: a root may hold a space.
  IFS='
'
  for root in $roots; do
    [ -e "$root" ] || [ -L "$root" ] || continue
    found=$(/usr/bin/find "$root" \( -path '.claude/worktrees' -o -path '.claude/settings.local.json' -o -path '.claude/scheduled_tasks.lock' -o -path '.claude/scheduled_tasks.json' -o -path '.claude/routines/.state' -o -path '.claude/checkpoints' -o -path '.claude/mailbox' -o -path '.claude/agent-registry.json' -o -path '.claude/agent-memory-local' -o -path '.claude/first-run' -o -path '.claude/assistant-daemon-state.json' -o -path '.codex/auth.json' -o -path '.codex/.credentials.json' -o -path '.codex/sessions' -o -path '.codex/archived_sessions' -o -path '.codex/history.jsonl' -o -path '.codex/session_index.jsonl' -o -path '.codex/log' -o -path '.codex/worktrees' -o -path '.codex/packages' -o -path '.codex/cache' -o -path '.codex/tmp' -o -path '.codex/.tmp' -o -path '.codex/shell_snapshots' -o -path '.codex/*.sqlite' ! -path '.codex/*/*' -o -path '.codex/*.sqlite-shm' ! -path '.codex/*/*' -o -path '.codex/*.sqlite-wal' ! -path '.codex/*/*' -o -name '.DS_Store' \) -prune -o "$@" -print) || exit 1
    [ -z "$found" ] || printf '%s\n' "$found" | /usr/bin/sort
  done
)

# True when the agent files git ignores differ from what the copy started with or last carried:
# other files or links, a file's bytes or a link's target; folders count by what they hold, as in
# Drakkar. A failed read counts as a change.
agent_files_changed() {
  [ -f "$record" ] || return 1
  roots=
  n=0
  while root=$(/usr/bin/plutil -extract "roots.$n" raw -o - "$record" 2>/dev/null); do
    roots="$roots$root
"
    n=$((n + 1))
  done
  for kind in '-type l' '! -type d ! -type l'; do
    # Word splitting makes the find tests of the kind.
    mine=$(agent_files_in "$copy" $kind) || return 0
    agreed=$(agent_files_in "$snapshot" $kind) || return 0
    [ "$mine" = "$agreed" ] || return 0
    [ -n "$mine" ] || continue
    printf '%s\n' "$mine" | while IFS= read -r name; do
      if [ "$kind" = '-type l' ]; then
        [ "$(/usr/bin/readlink "$copy/$name")" = "$(/usr/bin/readlink "$snapshot/$name")" ] || exit 1
      else
        /usr/bin/cmp -s "$copy/$name" "$snapshot/$name" || exit 1
      fi
    done || return 0
  done
  return 1
}

# Checks the copy at $1 and reads what removing it needs; says why and fails when it is not a copy the
# hook made or holds work.
check() {
  copy=$1
  gitdir=$(git -C "$copy" rev-parse --absolute-git-dir) || {
    say "not a git worktree"
    return 1
  }
  common=$(git -C "$copy" rev-parse --path-format=absolute --git-common-dir) || {
    say "not a git worktree"
    return 1
  }
  [ "$gitdir" != "$common" ] || {
    say "not a linked worktree"
    return 1
  }
  marker=$gitdir/drakkar.json
  [ "$(field createdBy)" = subagent ] || {
    say "not a copy Drakkar made"
    return 1
  }
  own=$(field branch)
  base=$(field base)
  parent=$(field parent)
  main=$(dirname "$common")
  [ -d "$parent" ] || parent=$main
  head=$(git -C "$copy" rev-parse --verify --quiet 'HEAD^{commit}') || {
    say "kept $copy: no commit checked out"
    return 1
  }
  branch=$(git -C "$copy" symbolic-ref --short --quiet HEAD) || branch=
  own_tip=
  if [ -n "$own" ]; then
    own_tip=$(git -C "$copy" rev-parse --verify --quiet "refs/heads/$own^{commit}") || own_tip=
  fi
  # Commits on a detached HEAD live only in the copy's reflog, which goes with it.
  if [ -z "$branch" ]; then
    [ "$head" = "$base" ] || {
      say "kept $copy: its detached HEAD moved from where it started"
      return 1
    }
  elif [ "$branch" != "$own" ]; then
    say "kept $copy: it is on $branch, not on its own branch $own"
    return 1
  fi
  held "$head" || {
    say "kept $copy: it has commits $parent lacks"
    return 1
  }
  if [ -n "$own_tip" ]; then
    held "$own_tip" || {
      say "kept $copy: $own has commits $parent lacks"
      return 1
    }
  fi
  store=$gitdir/drakkar-agent-files
  snapshot=$store/snapshot
  record=$store/state.json
  if agent_files_changed; then
    say "kept $copy: its agent files changed"
    return 1
  fi
}

# Removes the copy check read last, then the branch the hook made for it; keeps it when its HEAD moved
# since check read it: a commit made meanwhile may hold work its parent lacks.
remove_checked() {
  now=$(git -C "$copy" rev-parse --verify --quiet 'HEAD^{commit}') || now=
  now_branch=$(git -C "$copy" symbolic-ref --short --quiet HEAD) || now_branch=
  [ "$now" = "$head" ] && [ "$now_branch" = "$branch" ] || {
    say "kept $copy: its HEAD moved since it was checked"
    return 1
  }
  git -C "$main" worktree remove "$copy" >&2 || {
    say "kept $copy: it has changes"
    return 1
  }
  if [ -n "$own_tip" ]; then
    # Only the branch the hook made; from the parent, so -d asks whether the parent's branch holds it.
    git -C "$parent" branch -d "$own" >&2 || say "kept branch $own: not merged"
  fi
  return 0
}

# The id of the workspace of several repositories the copy at $1 is a project's copy of; empty for
# any other.
group_of() {
  go_gitdir=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  /usr/bin/plutil -extract groupID raw -o - "$go_gitdir/drakkar.json" 2>/dev/null
  return 0
}

if [ -e "$path/.git" ] && [ -z "$(group_of "$path")" ]; then
  check "$path" || exit 0
  remove_checked
  exit 0
fi

# A copy of a workspace of several repositories: the copies of all its projects go, or none. The
# projects' copies inside it first, the folder's own last.
copies=
for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
  [ -d "$entry" ] && [ ! -L "$entry" ] && [ -e "$entry/.git" ] || continue
  [ -n "$(group_of "$entry")" ] || keep "kept $path: ${entry##*/} is no copy of its workspace"
  copies="$copies$entry
"
done
if [ -e "$path/.git" ]; then
  copies="$copies$path
"
fi
[ -n "$copies" ] || keep "not a git worktree"
if [ ! -e "$path/.git" ]; then
  for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    [ -L "$entry" ] || [ -e "$entry/.git" ] || keep "kept $path: it holds ${entry##*/} of its own"
  done
fi
old_ifs=$IFS
IFS='
'
set -f
set -- $copies
set +f
IFS=$old_ifs
for each in "$@"; do
  check "$each" || exit 0
done
for each in "$@"; do
  check "$each" && remove_checked || exit 0
done
if [ -d "$path" ] && [ ! -e "$path/.git" ]; then
  # Only the links the hook made are left: the root's files and the agent files of the workspace.
  for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
    [ -L "$entry" ] && /bin/rm -f "${entry:?}"
  done
  rmdir "$path" 2>/dev/null || keep "kept $path: it holds files of its own"
fi
exit 0

"""###

    /// `claude-shim`.
    static let shim = ###"""
#!/bin/sh
# Written by Drakkar on every launch; do not edit. Runs your claude with Drakkar's hooks
# so a claude typed in a Drakkar shell shows its status in the pane.
shim='/Users/someone/Library/Application Support/Drakkar/bin/claude'
shims=$shim${DRAKKAR_SHIMS:+:$DRAKKAR_SHIMS}
old_ifs=$IFS
real=
set -f
IFS=:
for candidate in $PATH; do
  candidate=${candidate:-.}/claude
  [ -f "$candidate" ] && [ -x "$candidate" ] || continue
  for seen in $shims; do
    if [ "$candidate" -ef "$seen" ]; then continue 2; fi
  done
  real=$candidate
  break
done
IFS=$old_ifs
set +f
if [ -z "$real" ]; then
  for candidate in /Users/someone/.local/bin/claude /opt/homebrew/bin/claude; do
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then real=$candidate; break; fi
  done
fi
if [ -z "$real" ] || [ ! -x "$real" ]; then
  echo "claude: command not found" >&2
  exit 127
fi
export DRAKKAR_SHIMS="$shims"
if [ -n "${CLAUDECODE-}" ]; then
  unset DRAKKAR_AGENT_ID DRAKKAR_TOKEN DRAKKAR_HOOK_URL
  exec "$real" "$@"
fi
# Runs without Drakkar's settings file, whose env carries its proxy, take it from the environment.
run_alone() {
  proxy_env='/Users/someone/Library/Application Support/Drakkar/proxy.env'
  if [ -r "$proxy_env" ]; then . "$proxy_env"; fi
  exec "$real" "$@"
}
if [ -z "${DRAKKAR_PANE_ID-}" ] || [ -n "${DRAKKAR_AGENT_ID-}" ]; then
  run_alone "$@"
fi
case ${1-} in
  accept-program | attach | auth | auto-mode | config | doctor | gateway | import | install | kill | logs | mcp | migrate-installer | plugin | plugins | purge | rc | remote-control | respawn | rm | setup-token | stop | ultrareview | update | upgrade) run_alone "$@" ;;
esac
add_dirs=${DRAKKAR_ADD_DIRS-}
for arg in "$@"; do
  case $arg in
    --) break ;;
    --settings | --settings=* | -p | --print | --bg | --background) run_alone "$@" ;;
    --add-dir | --add-dir=*) add_dirs= ;;
  esac
done
export DRAKKAR_AGENT_ID="$DRAKKAR_PANE_ID"
export DRAKKAR_TOKEN=t0k3n
export DRAKKAR_HOOK_URL=http://127.0.0.1:41234/hook
# Claude Code sends http hooks through HTTPS_PROXY unless loopback is excepted.
no_proxy_hosts=${NO_PROXY:-${no_proxy-}}
no_proxy_hosts=${no_proxy_hosts:+$no_proxy_hosts,}127.0.0.1,localhost
export NO_PROXY="$no_proxy_hosts" no_proxy="$no_proxy_hosts"
# The plain secrets bound to the pane's project, as `export NAME='value'` lines; the token stays off
# the command line.
answer=$(curl -s -m 10 -d '' -w '\n%{http_code}' -K /dev/fd/3 \
  "${DRAKKAR_HOOK_URL%/hook}/env" 2>/dev/null 3<<DRAKKAR_HEADERS
header = "X-Drakkar-Token: $DRAKKAR_TOKEN"
header = "X-Drakkar-Agent: $DRAKKAR_AGENT_ID"
DRAKKAR_HEADERS
) || answer=
nl='
'
case $answer in
  *"$nl"200) secrets=${answer%"$nl"200} ;;
  *"$nl"403) secrets=; printf '%s\n' 'Drakkar: no connection secrets outside the pane'\''s own terminal (tmux, screen).' >&2 ;;
  *) secrets= ;;
esac
set -- --mcp-config '/Users/someone/Library/Application Support/Drakkar/claude-mcp.json' --settings '/Users/someone/Library/Application Support/Drakkar/claude-hooks.json' "$@"
flow_plugins=${DRAKKAR_FLOW_PLUGINS-}
if [ -n "$flow_plugins" ]; then
  for plugin in "$flow_plugins"/*; do
    [ -d "$plugin" ] || continue
    # The folder the link leads to now: the link moves on when the flow changes, and the session's hooks with it.
    plugin=$(cd -P "$plugin" && pwd -P) || continue
    set -- --plugin-dir "$plugin" "$@"
  done
fi
if [ -n "$add_dirs" ]; then
  export CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1
  kept=$#
  set -f
  IFS='
'
  for dir in $add_dirs; do set -- "$@" --add-dir "$dir"; done
  IFS=$old_ifs
  set +f
  # The folders go first: --add-dir takes several values, and the option after them ends the list.
  while [ "$kept" -gt 0 ]; do set -- "$@" "$1"; shift; kept=$((kept - 1)); done
fi
set -- "$real" "$@"
if [ -n "$secrets" ]; then
  export DRAKKAR_SECRETS="$secrets"
  exec /bin/sh -c 'eval "unset DRAKKAR_SECRETS; $DRAKKAR_SECRETS"; exec "$@"' sh "$@"
fi
exec "$@"

"""###
}
// swiftlint:enable all
