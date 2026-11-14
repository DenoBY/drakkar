#!/bin/sh
# Builds and tests what the app shares with a Linux host, DrakkarModel, DrakkarProtocol and DrakkarHost, on
# Linux, with the Linux host itself, whose tests run drakkar-host from this build; then links the shared modules
# alone into a static musl executable and stops when that executable pulls in full Foundation or ICU: only a
# Linux build sees an `import Foundation` or an API FoundationEssentials lacks, since on macOS they compile
# against Foundation. Scripts/build_host.sh checks the release drakkar-host the same way.
#
# Runs on Linux with the Static Linux SDK of the toolchain's version installed, as a user other than root whom the
# password database knows, with a home of its own, under an init that reaps: CI's linux jobs, or locally on a copy of
# the checkout in a volume that user owns (Package.swift Package.resolved Sources Tests Scripts, the gnu
# libghostty-vt in .build/ghostty-vt)
#   docker run --rm --init --user ubuntu -v <volume>:/work -w /work/src swift:<version>-noble \
#     sh -c 'swift sdk install <static-sdk-url> --checksum <sha256> && Scripts/check_shared_linux.sh'
# with the image, URL and shasum of Scripts/pins.env.
# On Linux the manifest leaves out the app, so no Vendor or GhosttyKit is needed.
set -eu
cd "$(dirname "$0")/.."

if [ "$(uname -s)" != Linux ]; then
    echo "Linux only: on macOS the shared modules build with the app." >&2
    exit 2
fi
# Root passes every permission the tests of permissions expect refused, and git run by root replaces /dev/null;
# ssh-keygen and ssh refuse a user the password database does not know, and SwiftPM keeps its SDKs in the home that
# database names, whatever $HOME says.
home=$(getent passwd "$(id -u)" | cut -d: -f6)
if [ "$(id -u)" = 0 ] || [ -z "$home" ] || [ ! -w "$home" ]; then
    echo "Run as a user other than root whom /etc/passwd knows, with a home it can write (docker run --user ubuntu)." >&2
    exit 2
fi

# The versions Package.resolved pins, and imports only of declared dependencies, as on macOS.
set -- --force-resolved-versions --explicit-target-dependency-import-check error
# The host's sessions link libghostty-vt: its glibc build for the tests (Scripts/build_ghostty_vt.sh <arch> gnu).
vt=${DRAKKAR_GHOSTTY_VT:-.build/ghostty-vt/$(uname -m)-gnu}
if [ ! -f "$vt/lib/libghostty-vt.a" ]; then
    echo "No libghostty-vt in $vt: Scripts/build_ghostty_vt.sh $(uname -m) gnu makes it." >&2
    exit 1
fi
# An absolute path: the compiler does not run in the package's folder.
vt=$(cd "$vt" && pwd)
# As in Scripts/check.sh: without a width Swift Testing starts every test at once, and their programs and daemons
# slow each other past the hang guards. Two tests a core.
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-$(($(nproc) * 2))}
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH
swift test "$@" -Xcc -I"$vt/include" -Xlinker -L"$vt/lib"

scratch=.build/static
swift build "$@" -c release --swift-sdk "$(uname -m)-swift-linux-musl" --scratch-path "$scratch" \
    --product DrakkarSharedProbe
autolink=$(find "$scratch" -name DrakkarSharedProbe.autolink | head -1)
if [ -z "$autolink" ]; then
    echo "No autolink file of DrakkarSharedProbe under $scratch." >&2
    exit 1
fi
echo "Libraries the probe links: $(sort -u "$autolink" | tr '\n' ' ')"
if grep -qxE -- '-l(Foundation|FoundationInternationalization|_FoundationICU)' "$autolink"; then
    echo "DrakkarModel, DrakkarProtocol or DrakkarHost pulls in full Foundation or ICU;" \
        "they may use FoundationEssentials only." >&2
    exit 1
fi

binary="$(swift build "$@" -c release --swift-sdk "$(uname -m)-swift-linux-musl" --scratch-path "$scratch" \
    --show-bin-path)/DrakkarSharedProbe"
llvm-objcopy --strip-all "$binary" "$scratch/DrakkarSharedProbe-stripped"
echo "Probe size after strip: $(wc -c <"$scratch/DrakkarSharedProbe-stripped") bytes"
