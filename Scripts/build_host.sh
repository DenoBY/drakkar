#!/bin/sh
# Builds drakkar-host, the host a Linux server runs, as one static musl binary:
# build/host/drakkar-host-<arch>, stripped. Stops when the binary links full Foundation or ICU, or is larger
# than 20 MiB.
#
# Usage: Scripts/build_host.sh aarch64|x86_64
#   DRAKKAR_HOST_BUILD  the build the binary reports and a Mac matches exactly; by default
#                       0.0.0+<commit>, with .dirty for uncommitted changes
#
# The build runs on Linux, in swift:<version>-noble with the Static Linux SDK of the same version. On macOS the
# script runs itself in that image in Docker, with its sources, caches and SDK in the volume drakkar-host-build:
# built from macOS, SwiftNIO's manifest adds a resource and with it all of Foundation and ICU. On Linux (CI) it
# needs that toolchain and SDK installed.
set -eu
cd "$(dirname "$0")/.."

# swift:6.4.2-noble; the toolchain and the Static Linux SDK must be the same version.
SWIFT_IMAGE=swift@sha256:bca121f6eb59fd80340d1296887b2698ed8f3eb9eca7d80c181f8af769dc7ee0
SWIFT_VERSION=6.4.2
STATIC_SDK=swift-6.4.2-RELEASE_static-linux-0.1.0
STATIC_SDK_URL=https://download.swift.org/swift-6.4.2-release/static-sdk/swift-6.4.2-RELEASE/$STATIC_SDK.artifactbundle.tar.gz
STATIC_SDK_SHA256=3786b179936d9cc9e266dd506bd1654176358d7b25288e243359f4d17cc4dc5a
MAX_BYTES=$((20 * 1024 * 1024))

arch=${1:-}
case $arch in
    aarch64 | x86_64) ;;
    *)
        echo "Usage: Scripts/build_host.sh aarch64|x86_64" >&2
        exit 64
        ;;
esac

if [ -z "${DRAKKAR_HOST_BUILD:-}" ]; then
    if commit=$(git rev-parse --short=12 HEAD 2>/dev/null); then
        DRAKKAR_HOST_BUILD="0.0.0+$commit"
        [ -z "$(git status --porcelain 2>/dev/null)" ] || DRAKKAR_HOST_BUILD="$DRAKKAR_HOST_BUILD.dirty"
    else
        DRAKKAR_HOST_BUILD=0.0.0+local
    fi
fi
# It names the binary's folder on a server, ~/.drakkar-host/bin/<build>/.
case $DRAKKAR_HOST_BUILD in
    *[!A-Za-z0-9._+-]* | .* | *..*)
        echo "DRAKKAR_HOST_BUILD may hold only letters, digits and . _ + -, and not start with a dot." >&2
        exit 64
        ;;
esac

if [ "$(uname -s)" = Darwin ]; then
    command -v docker >/dev/null || {
        echo "Docker is needed to build the Linux host on macOS." >&2
        exit 1
    }
    mkdir -p build/host
    # A proxy of this Mac goes into the container by name only: its value stays out of the command line.
    # The volume keeps the SDK, which SwiftPM looks for under root's home, and each CPU's scratch folder with
    # its package checkouts between runs.
    exec docker run --rm \
        -e HTTPS_PROXY -e HTTP_PROXY -e NO_PROXY -e https_proxy -e http_proxy -e no_proxy \
        -e DRAKKAR_HOST_BUILD="$DRAKKAR_HOST_BUILD" -e DRAKKAR_HOST_WORK=/work -e DRAKKAR_HOST_OUT=/out \
        -v "$PWD":/repo:ro -v drakkar-host-build:/work -v "$PWD/build/host":/out \
        "$SWIFT_IMAGE" sh -c '
            mkdir -p /work/home/.swiftpm
            rm -rf /root/.swiftpm
            ln -s /work/home/.swiftpm /root/.swiftpm
            exec sh /repo/Scripts/build_host.sh "$1"' build_host "$arch"
fi

if [ "$(uname -s)" != Linux ]; then
    echo "Builds on Linux, or on macOS through Docker." >&2
    exit 2
fi
case $(swift --version 2>&1) in
    *"Swift version $SWIFT_VERSION "*) ;;
    *)
        echo "Needs Swift $SWIFT_VERSION, the version of the Static Linux SDK." >&2
        exit 1
        ;;
esac
swift sdk list | grep -qx "$STATIC_SDK" || swift sdk install "$STATIC_SDK_URL" --checksum "$STATIC_SDK_SHA256"

work=${DRAKKAR_HOST_WORK:-.build/host}
out=${DRAKKAR_HOST_OUT:-build/host}
mkdir -p "$work/src" "$out"
# A copy, so the build can stamp it and resolve packages without touching the checkout; cp -p keeps the
# times, so an unchanged file is not compiled again.
rm -rf "$work/src/Sources" "$work/src/Tests"
cp -Rp Package.swift Package.resolved Sources Tests "$work/src/"
sed -i "s/^let hostBuild = .*/let hostBuild = \"$DRAKKAR_HOST_BUILD\"/" "$work/src/Sources/drakkar-host/HostBuild.swift"

scratch="$work/$arch"
set -- --package-path "$work/src" --scratch-path "$scratch" -c release --swift-sdk "$arch-swift-linux-musl" \
    --product drakkar-host -Xswiftc -Osize
swift build "$@"
binary="$(swift build "$@" --show-bin-path)/drakkar-host"

# The scratch folder builds drakkar-host alone, so its modules' autolink entries are what the binary links.
libraries=$(find "$scratch" -name '*.autolink' -exec cat {} + | sort -u)
if [ -z "$libraries" ]; then
    echo "No autolink entries under $scratch." >&2
    exit 1
fi
echo "Libraries drakkar-host links: $(echo "$libraries" | tr '\n' ' ')"
if echo "$libraries" | grep -qxE -- '-l(Foundation|FoundationInternationalization|_FoundationICU)'; then
    echo "drakkar-host pulls in full Foundation or ICU; the host may use FoundationEssentials only." >&2
    exit 1
fi

target="$out/drakkar-host-$arch"
llvm-objcopy --strip-all "$binary" "$target"
size=$(wc -c <"$target" | tr -d ' ')
echo "drakkar-host $DRAKKAR_HOST_BUILD for $arch: $target, $size bytes after strip"
if [ "$size" -gt "$MAX_BYTES" ]; then
    echo "drakkar-host is larger than $MAX_BYTES bytes." >&2
    exit 1
fi
