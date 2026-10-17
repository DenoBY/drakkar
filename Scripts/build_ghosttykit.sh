#!/bin/sh
# Builds Vendor/GhosttyKit.xcframework and Vendor/ghostty-resources from a
# pinned Ghostty commit. Needs Xcode with the Metal Toolchain
# (xcodebuild -downloadComponent MetalToolchain); Zig is fetched here because
# Ghostty requires an exact version that Homebrew does not ship.
#
# Small patches from Patches/ghostty are applied on top of the pinned commit (no
# fork). Builds are cached in $DRAKKAR_CACHE/artifacts per commit, patches and
# target, so other worktrees of this repository only copy the result. One build
# at a time per cache: a second run waits for the first and then reuses its
# artifact.
set -eu

GHOSTTY_COMMIT=291fd050b9e9c293c8adb6a140742649b7e42d3a
ZIG_VERSION=0.16.0
# shasum of zig-aarch64-macos-$ZIG_VERSION in https://ziglang.org/download/index.json
ZIG_SHA256=b23d70deaa879b5c2d486ed3316f7eaa53e84acf6fc9cc747de152450d401489
# native for local builds, universal for releases.
XCFRAMEWORK_TARGET=${XCFRAMEWORK_TARGET:-native}

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CACHE=${DRAKKAR_CACHE:-$HOME/.cache/drakkar}
VENDOR=$ROOT/Vendor
STAMP=$VENDOR/GhosttyKit.commit
PATCH_DIR=$ROOT/Patches/ghostty
PATCHES_ID=$( (cat "$PATCH_DIR"/*.patch 2>/dev/null || true) | shasum | cut -c1-12)
WANT="$GHOSTTY_COMMIT $PATCHES_ID $XCFRAMEWORK_TARGET"
ARTIFACT=$CACHE/artifacts/$GHOSTTY_COMMIT-$PATCHES_ID-$XCFRAMEWORK_TARGET

up_to_date() {
  [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ] && [ -d "$VENDOR/GhosttyKit.xcframework" ]
}

if up_to_date; then
  echo "GhosttyKit is up to date ($WANT)"
  exit 0
fi

# A git worktree links Vendor to the main checkout's when that has the same
# build: the files Package.swift falls back to, without a 130 MB copy.
COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
MAIN=${COMMON%/.git}
if [ -n "$COMMON" ] && [ "$MAIN" != "$ROOT" ]; then
  if [ ! -e "$VENDOR" ] && [ -f "$MAIN/Vendor/GhosttyKit.commit" ] \
    && [ "$(cat "$MAIN/Vendor/GhosttyKit.commit")" = "$WANT" ]; then
    ln -s "$MAIN/Vendor" "$VENDOR"
    echo "GhosttyKit linked from the main checkout ($WANT)"
    exit 0
  fi
  # A different build goes into a Vendor of the worktree's own: drop the link
  # (never write through it) and SwiftPM's cached manifests, which may still
  # point at the main checkout's.
  if [ -L "$VENDOR" ]; then rm "$VENDOR"; fi
  rm -f "$HOME"/Library/Caches/org.swift.swiftpm/manifests/manifest.db*
fi

# The Ghostty clone, Zig and the artifacts are shared by every checkout: a lock
# directory (mkdir is atomic) keeps a second build from checking out or
# patching the clone under the first. A lock whose owner has died is taken over.
mkdir -p "$CACHE"
LOCK=$CACHE/build.lock
until mkdir "$LOCK" 2>/dev/null; do
  owner=$(cat "$LOCK/pid" 2>/dev/null || true)
  if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then
    rm -rf "$LOCK"
    continue
  fi
  echo "Waiting for another GhosttyKit build (${owner:-starting})…"
  sleep 5
done
echo $$ >"$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT
trap 'exit 130' INT TERM

# The run that held the lock may have produced exactly this build.
if up_to_date; then
  echo "GhosttyKit is up to date ($WANT)"
  exit 0
fi

if [ ! -d "$ARTIFACT/GhosttyKit.xcframework" ]; then
  ZIG=$CACHE/zig-aarch64-macos-$ZIG_VERSION/zig
  if [ ! -x "$ZIG" ]; then
    archive=$CACHE/zig-$ZIG_VERSION.tar.xz
    curl -fsSL -o "$archive" "https://ziglang.org/download/$ZIG_VERSION/zig-aarch64-macos-$ZIG_VERSION.tar.xz"
    if ! echo "$ZIG_SHA256  $archive" | shasum -a 256 -c -s; then
      rm -f "$archive"
      echo "Zig $ZIG_VERSION archive does not match ZIG_SHA256" >&2
      exit 1
    fi
    rm -rf "$CACHE/zig-aarch64-macos-$ZIG_VERSION"
    tar -xJf "$archive" -C "$CACHE"
    rm -f "$archive"
  fi

  SRC=$CACHE/ghostty
  if [ ! -d "$SRC/.git" ]; then
    git clone --quiet --filter=blob:none https://github.com/ghostty-org/ghostty.git "$SRC"
  fi
  git -C "$SRC" fetch --quiet origin "$GHOSTTY_COMMIT"
  git -C "$SRC" checkout --quiet --force --detach "$GHOSTTY_COMMIT"
  git -C "$SRC" clean --quiet -fd src
  for patch in "$PATCH_DIR"/*.patch; do
    [ -e "$patch" ] || continue
    git -C "$SRC" apply "$patch"
  done

  # Zig's HTTP client cannot authenticate to a proxy (it gets 407), so its
  # dependency downloads go direct.
  (cd "$SRC" && env -u HTTPS_PROXY -u https_proxy -u HTTP_PROXY -u http_proxy -u ALL_PROXY -u all_proxy \
    "$ZIG" build \
    -Demit-xcframework=true \
    -Dxcframework-target="$XCFRAMEWORK_TARGET" \
    -Demit-macos-app=false \
    -Doptimize=ReleaseFast)

  # Assembled next to its final place and renamed: an interrupted copy never
  # passes for a finished artifact.
  partial=$ARTIFACT.partial
  rm -rf "$partial"
  mkdir -p "$partial"
  cp -R "$SRC/macos/GhosttyKit.xcframework" "$partial/GhosttyKit.xcframework"
  cp -R "$SRC/zig-out/share" "$partial/ghostty-resources"
  rm -rf "$ARTIFACT"
  mv "$partial" "$ARTIFACT"
fi

# Same for Vendor: the new copy is complete before the old one goes, and the
# stamp is written last.
mkdir -p "$VENDOR"
rm -f "$STAMP"
for part in GhosttyKit.xcframework ghostty-resources; do
  rm -rf "$VENDOR/$part.new"
  cp -R "$ARTIFACT/$part" "$VENDOR/$part.new"
  rm -rf "${VENDOR:?}/$part"
  mv "$VENDOR/$part.new" "$VENDOR/$part"
done
echo "$WANT" >"$STAMP"
echo "GhosttyKit ready ($WANT)"
