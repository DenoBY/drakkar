#!/bin/sh
# Pictures of the live app for the website and the docs: runs the scenario site-shots, where three real
# Claude Code agents work in a small sample project, and writes each picture as <id>.png into <folder>.
# The ids and the steps to each picture are SiteShotsScenario.shots; a new picture is one more entry there.
#
# Usage: Scripts/site_shots.sh <folder>   <id>.png and <id>.mp4 of each shot, and <id>-start.png, the film's first
#        frame, when the picture is not
#        SITE_SHOTS_ONLY=<id>,<id> Scripts/site_shots.sh <folder>   only those shots, after the same setup: a shot that
#        stands on an earlier one's steps (terminal-status-bar on workspace-settings) needs it named too
# Needs Docker: the project also has a place on a Linux server, Scripts/scenario_server.sh's container, with a real
# Claude Code there too, signed in with the user's own short-lived access token from the Keychain ("Claude Code-
# credentials"), handed to the run in its environment only and never shown or written; the refresh token stays
# where it is. The container installs Claude Code and python3 from the network.
#
# The agents run the user's own claude (the first on PATH) with their sign-in, on the sonnet model, for a few
# minutes. Run outside the sandbox, with Screen Recording for the terminal: the pictures are screencapture's.
set -u
cd "$(dirname "$0")/.."

out=${1:-}
if [ -z "$out" ]; then
    echo "Usage: Scripts/site_shots.sh <folder>" >&2
    exit 2
fi
claude=$(command -v claude) || {
    echo "No claude on PATH: the pictures need the real Claude Code." >&2
    exit 2
}
mkdir -p "$out" || exit 2

# The run's root in /tmp: the pictures show its paths, and there they name nothing of the user's.
tmp=/tmp
# Claude Code tells of an image on the clipboard under its prompt: the pictures start from an empty one.
pbcopy </dev/null
# A Claude Code session around this script (an agent running it) must not leak into the agents it starts.
for variable in $(env | sed -n 's/^\(CLAUDE[A-Z0-9_]*\)=.*/\1/p'); do unset "$variable"; done

# The access token of the Mac's own sign-in, for the server's Claude Code: only it, never the refresh token, and only
# in the run's environment. With `field minutes` the minutes it is still good for, with `field token` the token.
keychain_field() {
    security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null | python3 -I -c '
import json, sys, time
oauth = json.load(sys.stdin).get("claudeAiOauth", {})
if sys.argv[1] == "minutes":
    print(int((oauth.get("expiresAt", 0) / 1000 - time.time()) // 60))
else:
    print(oauth.get("accessToken", ""))
' "$1"
}
# The run takes up to 40 minutes, a run of chosen shots up to 20: a token good for less waits for the Mac's Claude
# Code to refresh it, which one short local question brings about once it is near its end.
need=40
[ -n "${SITE_SHOTS_ONLY:-}" ] && need=20
waited=0
asked=0
while :; do
    minutes=$(keychain_field minutes) || minutes=""
    if [ -z "$minutes" ]; then
        echo "No Claude Code sign-in in the Keychain: sign in with claude on this Mac first." >&2
        exit 2
    fi
    [ "$minutes" -ge "$need" ] && break
    if [ "$waited" -ge 45 ]; then
        echo "The Keychain's access token is good for $minutes min, under $need, after 45 min of waiting." >&2
        exit 2
    fi
    if [ "$asked" = 0 ] && [ "$minutes" -lt 4 ]; then
        "$claude" -p ok --model haiku >/dev/null 2>&1
        asked=1
        continue
    fi
    echo "The access token is good for $minutes min, the run wants $need: waiting for its refresh." >&2
    sleep 60
    waited=$((waited + 1))
done
token=$(keychain_field token)
case $token in
sk-ant-*) ;;
*)
    echo "The Keychain's sign-in has no access token." >&2
    exit 2
    ;;
esac

SITE_SHOTS_ONLY=${SITE_SHOTS_ONLY:-} SITE_SHOTS_SERVER_TOKEN=$token SITE_SHOTS_CLAUDE=$claude TMPDIR=$tmp SCENARIO_TIME_LIMIT=1860 Scripts/scenarios.sh --shots site-shots
status=$?
token=""

# The second launch takes them: scenarios.sh names a picture <n>-launch-2-<id>.png and a film
# <n>-launch-2-<id>.mp4, with <n>-launch-2-<id>.timeline.json beside a film that writes one; the first launch's
# pictures of Connect a server stay out, and so does the drawn stand-in of a picture screencapture could not take.
count=0
for file in build/scenarios/site-shots/[0-9]*-launch-2-*.png build/scenarios/site-shots/[0-9]*-launch-2-*.mp4 \
    build/scenarios/site-shots/[0-9]*-launch-2-*.timeline.json; do
    [ -e "$file" ] || continue
    name=${file##*/}
    case $name in *-drawn.png) continue ;; esac
    name=${name#*-}
    name=${name#launch-2-}
    cp "$file" "$out/$name" && count=$((count + 1))
done
# Welcome's pictures are the first launch's, taken before Connect a server: <n>-<id>.png.
for id in first-run welcome-list; do
    for file in build/scenarios/site-shots/[0-9]*-"$id".png; do
        [ -e "$file" ] || continue
        cp "$file" "$out/$id.png" && count=$((count + 1))
    done
done
echo "$count pictures and films in $out"

# The demo project, its workspaces and the empty folder of the docs' second project live in ~/Projects for paths that
# read as on any Mac: removed here, only when they carry the run's marker; then the agents' Claude Code sessions about
# them.
removed=0
[ -e "$HOME/Projects/bookmarks/.git/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/bookmarks" && removed=1
[ -e "$HOME/Projects/.worktrees/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/.worktrees" && removed=1
[ -e "$HOME/Projects/scratch/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/scratch" && removed=1
[ -e "$HOME/Projects/bookmarks-extension/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/bookmarks-extension"
if [ "$removed" = 1 ]; then
    home=$(printf '%s' "$HOME" | sed 's/[^A-Za-z0-9]/-/g')
    rm -rf "$HOME/.claude/projects/$home-Projects-bookmarks" "$HOME/.claude/projects/$home-Projects--worktrees-bookmarks-"* \
        "$HOME/.claude/projects/$home-Projects-scratch"
fi
exit "$status"
