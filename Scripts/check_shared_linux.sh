#!/bin/sh
# Builds and tests what the app shares with a Linux host, DrakkarModel, DrakkarProtocol, DrakkarLocalFiles, DrakkarLink
# and DrakkarHost, on Linux, with the Linux host itself, whose tests run drakkar-host from this build; then links the shared modules
# alone into a static musl executable and stops when that executable pulls in full Foundation or ICU: only a
# Linux build sees an `import Foundation` or an API FoundationEssentials lacks, since on macOS they compile
# against Foundation. Scripts/build_host.sh checks the release drakkar-host the same way.
#
# On macOS the script runs itself in SWIFT_IMAGE in Docker (Scripts/linux_docker.sh), after
# Scripts/build_ghostty_vt.sh <arch> gnu: as root it installs the Static Linux SDK in the shared volume and runs again
# as the image's user ubuntu on a copy of the checkout (Package.swift Package.resolved Sources Tests Scripts) in a
# volume of its own, drakkar-shared-linux-<hash of its path>, one run per checkout at a time. On Linux it needs Swift
# SWIFT_VERSION, a user other than root whom the password database knows, with a home of its own, and an init that
# reaps; with --docker it runs in Docker as on macOS (a CI runner, which has Docker but not that Swift). The manifest
# on Linux leaves out the app, so no Vendor or GhosttyKit is needed.
#
# Usage: Scripts/check_shared_linux.sh [--docker] [--force]
# Through Docker, a run on exactly the files of one that passed is skipped unless --force or DRAKKAR_FORCE=1
# (Scripts/passed_runs.sh), and one that runs waits its turn in the Mac's queue of heavy runs (Scripts/machine_lock.sh).
set -eu
cd "$(dirname "$0")/.."
# shellcheck source=Scripts/pins.env
. Scripts/pins.env
# shellcheck source=Scripts/linux_docker.sh
. Scripts/linux_docker.sh

passed_force=${DRAKKAR_FORCE:-0}
docker=0
[ "$(uname -s)" = Darwin ] && docker=1
for option in "$@"; do
    case $option in
        --docker) docker=1 ;;
        --force) passed_force=1 ;;
    esac
done

if [ "$docker" = 1 ]; then
    case $(uname -m) in
        arm64 | aarch64) arch=aarch64 ;;
        *) arch=x86_64 ;;
    esac
    # shellcheck source=Scripts/passed_runs.sh
    . Scripts/passed_runs.sh
    # What the run copies into Docker, all it reads.
    passed_basis Package.swift Package.resolved Sources Tests Scripts
    if passed_all Scripts/check_shared_linux.sh shared-linux; then exit 0; fi
    # shellcheck source=Scripts/machine_lock.sh
    . Scripts/machine_lock.sh
    queue_heavy "Scripts/check_shared_linux.sh $*"
    sweep_checkout_volumes
    sh Scripts/build_ghostty_vt.sh "$arch" gnu >&2
    swift_docker --init -e DRAKKAR_SHARED_WORK=/work -e DRAKKAR_GHOSTTY_VT=/ghostty-vt \
        -v "$PWD":/repo:ro -v "$(checkout_volume drakkar-shared-linux)":/work \
        -v "$PWD/.build/ghostty-vt/$arch-gnu":/ghostty-vt:ro \
        "$SWIFT_IMAGE" sh /repo/Scripts/check_shared_linux.sh
    passed_remember "Scripts/check_shared_linux.sh $*" shared-linux
    exit
fi
if [ "$(uname -s)" != Linux ]; then
    echo "Runs on Linux, or on macOS through Docker." >&2
    exit 2
fi
check_swift_version

# In Docker from macOS: root installs the SDK and gives the volume to ubuntu, who copies the checkout into it. The copy
# gets a build name with a version: HostDaemonTests makes older and newer hosts out of this one by it.
if [ -n "${DRAKKAR_SHARED_WORK:-}" ] && [ "$(id -u)" = 0 ]; then
    install_static_sdk
    mkdir -p "$DRAKKAR_SHARED_WORK/src"
    chown ubuntu:ubuntu "$DRAKKAR_SHARED_WORK" "$DRAKKAR_SHARED_WORK/src"
    exec flock "$DRAKKAR_SHARED_WORK/.lock" \
        setpriv --reuid=ubuntu --regid=ubuntu --init-groups env HOME=/home/ubuntu sh -c '
            cd "$1/src" && rm -rf Sources Tests Scripts \
                && cp -Rp /repo/Package.swift /repo/Package.resolved /repo/Sources /repo/Tests /repo/Scripts . \
                && echo "let hostBuild = \"0.0.0+shared-linux\"" >Sources/drakkar-host/HostBuild.swift \
                && exec sh Scripts/check_shared_linux.sh
        ' copy "$DRAKKAR_SHARED_WORK"
fi
# Root passes every permission the tests of permissions expect refused, and git run by root replaces /dev/null;
# ssh-keygen and ssh refuse a user the password database does not know, and SwiftPM keeps its SDKs in the home that
# database names, whatever $HOME says.
home=$(getent passwd "$(id -u)" | cut -d: -f6)
if [ "$(id -u)" = 0 ] || [ -z "$home" ] || [ ! -w "$home" ]; then
    echo "Run as a user other than root whom /etc/passwd knows, with a home it can write (docker run --user ubuntu)." >&2
    exit 2
fi

sdks=$(static_sdk_flags)
# $sdks is unquoted: it is empty or a flag and a path without spaces.
# shellcheck disable=SC2086
swift sdk list $sdks | grep -qx "$STATIC_SDK" || install_static_sdk
# A test that needs drakkar-host fails here instead of skipping without it (LinuxMachines).
CI=1
export CI

# Imports only of direct dependencies, the Linux host's targets too, which the manifest on macOS leaves out.
swift Scripts/check_imports.swift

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
# shellcheck disable=SC2086
swift build "$@" -c release --swift-sdk "$(uname -m)-swift-linux-musl" $sdks --scratch-path "$scratch" \
    --product DrakkarSharedProbe
autolink=$(find "$scratch" -name DrakkarSharedProbe.autolink | head -1)
if [ -z "$autolink" ]; then
    echo "No autolink file of DrakkarSharedProbe under $scratch." >&2
    exit 1
fi
echo "Libraries the probe links: $(sort -u "$autolink" | tr '\n' ' ')"
if grep -qxE -- '-l(Foundation|FoundationInternationalization|_FoundationICU)' "$autolink"; then
    echo "DrakkarModel, DrakkarProtocol, DrakkarLocalFiles, DrakkarLink or DrakkarHost pulls in full Foundation or ICU;" \
        "they may use FoundationEssentials only." >&2
    exit 1
fi

# shellcheck disable=SC2086
binary="$(swift build "$@" -c release --swift-sdk "$(uname -m)-swift-linux-musl" $sdks --scratch-path "$scratch" \
    --show-bin-path)/DrakkarSharedProbe"
llvm-objcopy --strip-all "$binary" "$scratch/DrakkarSharedProbe-stripped"
echo "Probe size after strip: $(wc -c <"$scratch/DrakkarSharedProbe-stripped") bytes"
