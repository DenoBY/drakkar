#!/bin/sh
# Pictures of the live app for the website and the docs: runs the scenario site-shots, where Claude Code agents work in
# a small sample project, and writes each picture as <id>.png into <folder>. Each claude is Scripts/replay-claude.py
# with Scripts/replay/site.py: a scripted session, the same in every take, with no account and no network.
# The ids and the steps to each picture are SiteShotsScenario.shots; a new picture is one more entry there.
#
# Usage: Scripts/site_shots.sh <folder>   <id>.png and <id>.mp4 of each shot, and <id>-start.png, the film's first
#        frame, when the picture is not
#        SITE_SHOTS_ONLY=<id>,<id> Scripts/site_shots.sh <folder>   only those shots, after the same setup: a shot that
#        stands on an earlier one's steps (terminal-status-bar on workspace-settings) needs it named too
# Needs Docker: the project also has a place on a Linux server, Scripts/scenario_server.sh's container, which installs
# python3 and zsh from the network. Run outside the sandbox, with Screen Recording for the terminal: the pictures are
# screencapture's.
set -u
cd "$(dirname "$0")/.."

out=${1:-}
if [ -z "$out" ]; then
    echo "Usage: Scripts/site_shots.sh <folder>" >&2
    exit 2
fi
mkdir -p "$out" || exit 2

# The run's root in /tmp: the pictures show its paths, and there they name nothing of the user's.
tmp=/tmp
# English numbers for the English site (50.59 GB, not 50,59 GB) whatever the Mac's region; en_GB rather than en_US
# keeps the 24-hour clock and the day before the month the pictures have always had.
SITE_SHOTS_ONLY=${SITE_SHOTS_ONLY:-} TMPDIR=$tmp SCENARIO_TIME_LIMIT=1860 SCENARIO_LOCALE=en_GB \
    Scripts/scenarios.sh --shots site-shots
status=$?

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
# Welcome's pictures and the setup's Requirements are the first launch's: <n>-<id>.png.
for id in first-run welcome-list server-requirements; do
    for file in build/scenarios/site-shots/[0-9]*-"$id".png; do
        [ -e "$file" ] || continue
        cp "$file" "$out/$id.png" && count=$((count + 1))
    done
done
echo "$count pictures and films in $out"

# The demo project, its workspaces and the empty folder of the docs' second project live in ~/Projects for paths that
# read as on any Mac: removed here, only when they carry the run's marker.
[ -e "$HOME/Projects/bookmarks/.git/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/bookmarks"
[ -e "$HOME/Projects/.worktrees/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/.worktrees"
[ -e "$HOME/Projects/scratch/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/scratch"
[ -e "$HOME/Projects/bookmarks-extension/.drakkar-site-shots" ] && rm -rf "$HOME/Projects/bookmarks-extension"
exit "$status"
