#!/bin/sh
# Builds drakkar-host, the host a Linux server runs, as one static musl binary:
# build/host/drakkar-host-<arch>, stripped. Stops when the binary links full Foundation or ICU, is larger
# than 48 MiB, or does not report the build it was given.
#
# Usage: Scripts/build_host.sh aarch64|x86_64
#   DRAKKAR_HOST_BUILD  the build the binary reports and a Mac matches exactly; by default this checkout's,
#                       as Scripts/build_name.sh prints it (VERSION+<commit>, .dirty for uncommitted changes);
#                       Scripts/package_app.sh passes the app's
#   DRAKKAR_HOST_OUT    the folder the binary goes to; build/host by default
#   DRAKKAR_GHOSTTY_VT  the folder of libghostty-vt for the architecture (lib/, include/); by default
#                       .build/ghostty-vt/<arch>, which on macOS Scripts/build_ghostty_vt.sh makes first
#
# The build runs on Linux, in swift:<version>-noble with the Static Linux SDK of the same version, with the
# package versions Package.resolved pins. On macOS the script runs itself in that image in Docker: built from
# macOS, SwiftNIO's manifest adds a resource and with it all of Foundation and ICU. The SDK is kept in the
# volume drakkar-host-sdk, shared by every checkout; each checkout's copy of the sources and its build folders
# in a volume of its own, drakkar-host-build-<hash of its path> (Scripts/linux_docker.sh), in the Mac's queue of
# heavy runs (Scripts/machine_lock.sh). On Linux the script needs that toolchain and installs the SDK.
set -eu
cd "$(dirname "$0")/.."

# SWIFT_IMAGE, SWIFT_VERSION and the Static Linux SDK of the same version.
# shellcheck source=Scripts/pins.env
. Scripts/pins.env
# shellcheck source=Scripts/linux_docker.sh
. Scripts/linux_docker.sh
# Full Foundation with ICU adds some 44 MB to the host's own, which with TLS is up to 43 MiB: the limit catches it.
MAX_BYTES=$((48 * 1024 * 1024))

arch=${1:-}
case $arch in
    aarch64 | x86_64) ;;
    *)
        echo "Usage: Scripts/build_host.sh aarch64|x86_64" >&2
        exit 64
        ;;
esac

if [ -z "${DRAKKAR_HOST_BUILD:-}" ]; then
    DRAKKAR_HOST_BUILD=$(sh Scripts/build_name.sh)
fi
# It names the binary's folder on a server, ~/.drakkar-host/bin/<build>/, and goes into a Swift string.
case $DRAKKAR_HOST_BUILD in
    *[!A-Za-z0-9._+-]* | .* | *..*)
        echo "DRAKKAR_HOST_BUILD may hold only letters, digits and . _ + -, and not start with a dot." >&2
        exit 64
        ;;
esac

if [ "$(uname -s)" = Darwin ]; then
    # shellcheck source=Scripts/machine_lock.sh
    . Scripts/machine_lock.sh
    queue_heavy "Scripts/build_host.sh $arch"
    sweep_checkout_volumes
    out=${DRAKKAR_HOST_OUT:-build/host}
    mkdir -p "$out"
    out=$(cd "$out" && pwd)
    volume=$(checkout_volume drakkar-host-build)
    vt=${DRAKKAR_GHOSTTY_VT:-}
    if [ -z "$vt" ]; then
        sh Scripts/build_ghostty_vt.sh "$arch" >&2
        vt=$PWD/.build/ghostty-vt/$arch
    fi
    # The lock keeps two builds of this checkout, of either CPU, from sharing its volume at once.
    swift_docker \
        -e DRAKKAR_HOST_BUILD="$DRAKKAR_HOST_BUILD" -e DRAKKAR_HOST_WORK=/work -e DRAKKAR_HOST_OUT=/out \
        -e DRAKKAR_GHOSTTY_VT=/ghostty-vt \
        -v "$PWD":/repo:ro -v "$volume":/work -v "$out":/out -v "$vt":/ghostty-vt:ro \
        "$SWIFT_IMAGE" flock /work/.lock sh /repo/Scripts/build_host.sh "$arch"
    exit
fi

if [ "$(uname -s)" != Linux ]; then
    echo "Builds on Linux, or on macOS through Docker." >&2
    exit 2
fi
check_swift_version
install_static_sdk
sdks=$(static_sdk_flags)

vt=${DRAKKAR_GHOSTTY_VT:-$PWD/.build/ghostty-vt/$arch}
if [ ! -f "$vt/lib/libghostty-vt.a" ]; then
    echo "No libghostty-vt in $vt: Scripts/build_ghostty_vt.sh $arch makes it." >&2
    exit 1
fi

work=${DRAKKAR_HOST_WORK:-.build/host}/$arch
out=${DRAKKAR_HOST_OUT:-build/host}
mkdir -p "$work/src" "$out"
# A copy, so the build can stamp it and resolve packages without touching the checkout; cp -p keeps the
# times, so an unchanged file is not compiled again.
rm -rf "$work/src/Sources" "$work/src/Tests"
cp -Rp Package.swift Package.resolved Sources Tests "$work/src/"
stamp="$work/src/Sources/drakkar-host/HostBuild.swift"
printf '/// The build this binary is, which a Mac matches exactly.\nlet hostBuild = "%s"\n' "$DRAKKAR_HOST_BUILD" >"$stamp"
grep -qxF "let hostBuild = \"$DRAKKAR_HOST_BUILD\"" "$stamp"

scratch="$work/scratch"
# A section per function, so the linker leaves out what nothing calls, and code folded only where no address of it
# is taken: --icf=all folds what Swift's runtime tells apart, and the host stops answering.
# $sdks is unquoted: it is empty or a flag and a path without spaces.
set -- --package-path "$work/src" --scratch-path "$scratch" -c release --swift-sdk "$arch-swift-linux-musl" \
    $sdks --force-resolved-versions --explicit-target-dependency-import-check error \
    --product drakkar-host -Xswiftc -Osize -Xswiftc -Xfrontend -Xswiftc -function-sections \
    -Xcc -ffunction-sections -Xcc -fdata-sections -Xcc -I"$vt/include" -Xlinker -L"$vt/lib" -Xlinker --icf=safe
# The build compiles again neither for other flags nor for another libghostty-vt: a change of either starts afresh.
inputs="$* $(cksum <"$vt/lib/libghostty-vt.a")"
if [ "$(cat "$work/inputs" 2>/dev/null)" != "$inputs" ]; then
    rm -rf "$scratch/out" "$scratch"/*-swift-linux-musl
    printf '%s' "$inputs" >"$work/inputs"
fi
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
# A binary of this machine's CPU runs here: it must report the build it was given.
if [ "$(uname -m)" = "$arch" ]; then
    reported=$("$target" version)
    case $reported in
        *"\"build\":\"$DRAKKAR_HOST_BUILD\""*) ;;
        *)
            echo "drakkar-host reports $reported, not the build $DRAKKAR_HOST_BUILD." >&2
            exit 1
            ;;
    esac
fi
