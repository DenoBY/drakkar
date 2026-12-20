#!/bin/sh
# Runs a command in the Mac's queue of heavy runs (Scripts/machine_lock.sh), for what no script of ours queues:
# a swift test wider than a suite or two.
#
# Usage: Scripts/heavy.sh swift test --filter DrakkarStateTests
set -u
# shellcheck source=Scripts/machine_lock.sh
. "$(dirname "$0")/machine_lock.sh"
queue_heavy "$*"
"$@"
