#!/bin/zsh
# Runs the tests of Scripts/migrate_data_to_remote_mode.py on copies of main-data/ in temporary folders.
# Usage: Scripts/tests/migrate_data_to_remote_mode/run.sh
set -euo pipefail
here=${0:A:h}
exec /usr/bin/python3 -B -m unittest discover -s "$here" -p 'test_*.py' -v
