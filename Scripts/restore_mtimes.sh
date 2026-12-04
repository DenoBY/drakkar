#!/bin/sh
# Gives each tracked file the time of the last commit that changed it. A checkout stamps every file with the time of
# the checkout, so a build folder restored from CI's cache would compile everything again; with commit times only the
# files changed since the cached build are newer. Needs the history: actions/checkout with fetch-depth 0.
set -eu
cd "$(dirname "$0")/.."
git -c core.quotePath=false log --format=@%ct --name-only --no-renames --diff-merges=first-parent HEAD | perl -ne '
    chomp;
    if (/^@(\d+)$/) { $time = $1; next }
    next if $_ eq "" || $seen{$_}++;
    utime $time, $time, $_ if -f $_;
'
