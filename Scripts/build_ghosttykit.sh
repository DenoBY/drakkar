#!/bin/sh
# Builds Vendor/GhosttyKit.xcframework and Vendor/ghostty-resources from a
# pinned Ghostty commit. Needs Xcode with the Metal Toolchain
# (xcodebuild -downloadComponent MetalToolchain); Zig is fetched here because
# Ghostty requires an exact version that Homebrew does not ship.
#
# Small patches from Patches/ghostty are applied on top of the pinned commit (no
# fork). Builds are cached in $DRAKKAR_CACHE/artifacts per commit, patches and
# target, so other worktrees of this repository only copy the result.
set -eu

GHOSTTY_COMMIT=291fd050b9e9c293c8adb6a140742649b7e42d3a
ZIG_VERSION=0.16.0
# native for local builds, universal for releases.
XCFRAMEWORK_TARGET=${XCFRAMEWORK_TARGET:-native}

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CACHE=${DRAKKAR_CACHE:-$HOME/.cache/drakkar}
VENDOR=$ROOT/Vendor
STAMP=$VENDOR/GhosttyKit.commit
PATCHES=$(ls "$ROOT"/Patches/ghostty/*.patch 2>/dev/null || true)
PATCHES_ID=$( (cat $PATCHES 2>/dev/null || true) | shasum | cut -c1-12)
WANT="$GHOSTTY_COMMIT $PATCHES_ID $XCFRAMEWORK_TARGET"
ARTIFACT=$CACHE/artifacts/$GHOSTTY_COMMIT-$PATCHES_ID-$XCFRAMEWORK_TARGET

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ] && [ -d "$VENDOR/GhosttyKit.xcframework" ]; then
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

if [ ! -d "$ARTIFACT/GhosttyKit.xcframework" ]; then
  ZIG=$CACHE/zig-aarch64-macos-$ZIG_VERSION/zig
  if [ ! -x "$ZIG" ]; then
    mkdir -p "$CACHE"
    curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-aarch64-macos-$ZIG_VERSION.tar.xz" | tar -xJ -C "$CACHE"
  fi

  SRC=$CACHE/ghostty
  if [ ! -d "$SRC/.git" ]; then
    git clone --quiet --filter=blob:none https://github.com/ghostty-org/ghostty.git "$SRC"
  fi
  git -C "$SRC" fetch --quiet origin "$GHOSTTY_COMMIT"
  git -C "$SRC" checkout --quiet --force --detach "$GHOSTTY_COMMIT"
  git -C "$SRC" clean --quiet -fd src
  for patch in $PATCHES; do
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

  rm -rf "$ARTIFACT"
  mkdir -p "$ARTIFACT"
  cp -R "$SRC/macos/GhosttyKit.xcframework" "$ARTIFACT/GhosttyKit.xcframework"
  cp -R "$SRC/zig-out/share" "$ARTIFACT/ghostty-resources"
fi

mkdir -p "$VENDOR"
rm -rf "$VENDOR/GhosttyKit.xcframework" "$VENDOR/ghostty-resources"
cp -R "$ARTIFACT/GhosttyKit.xcframework" "$VENDOR/GhosttyKit.xcframework"
cp -R "$ARTIFACT/ghostty-resources" "$VENDOR/ghostty-resources"
echo "$WANT" > "$STAMP"
echo "GhosttyKit ready ($WANT)"
