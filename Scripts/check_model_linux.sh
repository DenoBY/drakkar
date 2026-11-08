#!/bin/sh
# Builds and tests DrakkarModel on Linux, then links it alone into a static musl executable and stops when
# that executable pulls in full Foundation or ICU: only a Linux build sees an `import Foundation` or an API
# FoundationEssentials lacks, since on macOS the model compiles against Foundation.
#
# Runs on Linux with the Static Linux SDK of the toolchain's version installed: CI's linux job, or locally
#   docker run --rm -v "$PWD":/src -w /src swift:<version>-noble sh -c \
#     'swift sdk install <static-sdk-url> --checksum <sha256> && Scripts/check_model_linux.sh'
# On Linux the manifest leaves out the app, so no Vendor or GhosttyKit is needed.
set -eu
cd "$(dirname "$0")/.."

if [ "$(uname -s)" != Linux ]; then
    echo "Linux only: on macOS the model builds with the app." >&2
    exit 2
fi

swift test

scratch=.build/static
swift build -c release --swift-sdk "$(uname -m)-swift-linux-musl" --scratch-path "$scratch" --product DrakkarModelProbe
autolink=$(find "$scratch" -name DrakkarModelProbe.autolink | head -1)
if [ -z "$autolink" ]; then
    echo "No autolink file of DrakkarModelProbe under $scratch." >&2
    exit 1
fi
echo "Libraries the probe links: $(sort -u "$autolink" | tr '\n' ' ')"
if grep -qxE -- '-l(Foundation|FoundationInternationalization|_FoundationICU)' "$autolink"; then
    echo "DrakkarModel pulls in full Foundation or ICU; it may use FoundationEssentials only." >&2
    exit 1
fi

binary="$(swift build -c release --swift-sdk "$(uname -m)-swift-linux-musl" --scratch-path "$scratch" \
    --show-bin-path)/DrakkarModelProbe"
llvm-objcopy --strip-all "$binary" "$scratch/DrakkarModelProbe-stripped"
echo "Probe size after strip: $(wc -c <"$scratch/DrakkarModelProbe-stripped") bytes"
