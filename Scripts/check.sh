#!/bin/sh
# Runs every mechanical check in the order the review skill expects:
# build, lint, format, tests. Stops at the first failure.
set -eu
cd "$(dirname "$0")/.."

Scripts/build_ghosttykit.sh
swift build --explicit-target-dependency-import-check error
swiftlint lint --strict --quiet
swift format lint --strict --recursive Package.swift Sources Tests Scripts
swift test --explicit-target-dependency-import-check error
