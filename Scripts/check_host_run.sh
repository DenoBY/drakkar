#!/bin/sh
# Runs the release drakkar-host binaries as they are on the systems a server has: ALPINE_IMAGE (musl) and
# UBUNTU_IMAGE (glibc) of Scripts/pins.env. The images run for Docker's own CPU and the other CPU's binary through its
# emulation: a pinned digest holds one platform in Docker's store, so --platform of the other fails ("cannot overwrite
# digest"), and the binaries are static. Each must report Linux and the build, and its check must answer (1 is fine: a
# bare image lacks what Drakkar needs on a server).
#
# Usage: Scripts/check_host_run.sh [folder]
#   folder              where drakkar-host-aarch64 and drakkar-host-x86_64 are; build/host-package by default,
#                       where Scripts/package_app.sh builds them
#   DRAKKAR_HOST_BUILD  the build they must report; by default the one drakkar-host-aarch64 reports, the same for both
set -eu
cd "$(dirname "$0")/.."
# shellcheck source=Scripts/pins.env
. Scripts/pins.env

folder=${1:-build/host-package}
for arch in aarch64 x86_64; do
    [ -x "$folder/drakkar-host-$arch" ] || {
        echo "No drakkar-host-$arch in $folder." >&2
        exit 1
    }
done
folder=$(cd "$folder" && pwd)

run() {
    docker run --rm -v "$folder:/host:ro" "$1" "/host/drakkar-host-$2" "$3"
}

build=${DRAKKAR_HOST_BUILD:-}
for arch in aarch64 x86_64; do
    for image in "$ALPINE_IMAGE" "$UBUNTU_IMAGE"; do
        echo "== $arch in $image"
        version=$(run "$image" "$arch" version)
        echo "$version"
        if [ -z "$build" ]; then
            build=$(echo "$version" | sed -n 's/.*"build":"\([^"]*\)".*/\1/p')
        fi
        case $version in
            *"\"build\":\"$build\""*"\"os\":\"linux\""*) ;;
            *)
                echo "drakkar-host-$arch does not report Linux and the build $build." >&2
                exit 1
                ;;
        esac
        status=0
        report=$(run "$image" "$arch" check) || status=$?
        echo "$report"
        if [ "$status" -gt 1 ] || ! echo "$report" | grep -q '"problems" :'; then
            echo "drakkar-host-$arch check failed in $image (exit $status)." >&2
            exit 1
        fi
    done
done
echo "drakkar-host $build runs in Alpine and Ubuntu on both CPUs."
