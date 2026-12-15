# shellcheck shell=sh
# What Scripts/build_host.sh and Scripts/check_shared_linux.sh share to run on Linux: from macOS, the image
# SWIFT_IMAGE in Docker; on Linux, the Swift and Static Linux SDK of SWIFT_VERSION. Sourced from the repository's
# root after Scripts/pins.env.

# The Docker volume of this checkout for <name>: its copy of the sources and its build folders.
checkout_volume() {
    printf '%s-%s' "$1" "$(printf '%s' "$PWD" | shasum -a 256 | cut -c1-12)"
}

# Removes the checkout volumes of drakkar-shared-linux and drakkar-host-build whose checkout git no longer lists:
# each workspace makes its own, gigabytes each, and deleting the workspace leaves them. This checkout's stays
# whatever path git gives it; Docker refuses a volume a running build holds. Quiet unless it removes one.
sweep_checkout_volumes() (
    command -v docker >/dev/null || exit 0
    # Outside a git checkout no list says which volumes are dead: keep them all.
    checkouts=$(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p') || exit 0
    [ -n "$checkouts" ] || exit 0
    live=$(printf '%s\n%s\n' "$checkouts" "$PWD" | while IFS= read -r path; do
        printf '%s' "$path" | shasum -a 256 | cut -c1-12
    done)
    docker volume ls -q --filter name=drakkar-shared-linux- --filter name=drakkar-host-build- 2>/dev/null |
        while IFS= read -r volume; do
            case $volume in
                drakkar-shared-linux-* | drakkar-host-build-*) ;;
                *) continue ;;
            esac
            printf '%s\n' "$live" | grep -qxF -- "${volume##*-}" && continue
            if docker volume rm "$volume" >/dev/null 2>&1; then
                echo "Removed the Docker volume $volume of a deleted checkout." >&2
            fi
        done
)

# docker run --rm with the given options, image and command. A proxy of this Mac goes in by name only, its value
# stays out of the command line: Docker Desktop's own proxy gives git ~10 KB/s. The Static Linux SDK lives in the
# volume drakkar-host-sdk, shared by every checkout, at /sdk.
swift_docker() {
    command -v docker >/dev/null || {
        echo "Docker is needed to build and check the Linux side on macOS." >&2
        return 1
    }
    docker run --rm \
        -e HTTPS_PROXY -e HTTP_PROXY -e NO_PROXY -e https_proxy -e http_proxy -e no_proxy \
        -e DRAKKAR_HOST_SDKS=/sdk -v drakkar-host-sdk:/sdk "$@"
}

# On Linux: stops unless swift is SWIFT_VERSION, the version of the Static Linux SDK.
check_swift_version() {
    case $(swift --version 2>&1) in
        *"Swift version $SWIFT_VERSION "*) ;;
        *)
            echo "Needs Swift $SWIFT_VERSION, the version of the Static Linux SDK." >&2
            return 1
            ;;
    esac
}

# On Linux: installs the Static Linux SDK unless it is there, in DRAKKAR_HOST_SDKS (Docker's shared volume) under a
# lock of its own, or where SwiftPM keeps it. swift build finds it with $(static_sdk_flags).
install_static_sdk() {
    if [ -n "${DRAKKAR_HOST_SDKS:-}" ]; then
        flock "$DRAKKAR_HOST_SDKS/.lock" sh -c '
            swift sdk list --swift-sdks-path "$1" | grep -qx "$2" \
                || swift sdk install "$3" --checksum "$4" --swift-sdks-path "$1"
        ' install_sdk "$DRAKKAR_HOST_SDKS" "$STATIC_SDK" "$STATIC_SDK_URL" "$STATIC_SDK_SHA256"
    else
        swift sdk list | grep -qx "$STATIC_SDK" || swift sdk install "$STATIC_SDK_URL" --checksum "$STATIC_SDK_SHA256"
    fi
}

# The flag that points swift build at DRAKKAR_HOST_SDKS, or nothing. Unquoted where used: a path without spaces.
static_sdk_flags() {
    if [ -n "${DRAKKAR_HOST_SDKS:-}" ]; then printf -- '--swift-sdks-path %s' "$DRAKKAR_HOST_SDKS"; fi
}
