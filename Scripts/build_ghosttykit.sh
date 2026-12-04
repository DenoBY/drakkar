#!/bin/sh
# Builds Vendor/GhosttyKit.xcframework and Vendor/ghostty-resources from a
# pinned Ghostty commit (Scripts/pins.env). Needs Xcode with the Metal Toolchain
# (xcodebuild -downloadComponent MetalToolchain); Zig is fetched here because
# Ghostty requires an exact version that Homebrew does not ship.
#
# Small patches from Patches/ghostty are applied on top of the pinned commit (no
# fork). Builds are cached in $DRAKKAR_CACHE/artifacts per commit, patches, Zig
# version with build flags, and target, so other worktrees of this repository
# only copy the result. One build at a time per cache: a second run waits for
# the first and then reuses its artifact.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# GHOSTTY_COMMIT, ZIG_VERSION and ZIG_SHA256.
# shellcheck source=Scripts/pins.env
. "$ROOT/Scripts/pins.env"
# Without Sentry: its crash handler caught the app's crashes and exited, so macOS kept no crash report.
ZIG_BUILD_FLAGS="-Demit-xcframework=true -Demit-macos-app=false -Doptimize=ReleaseFast -Dsentry=false"
# native for local builds, universal for releases.
XCFRAMEWORK_TARGET=${XCFRAMEWORK_TARGET:-native}

CACHE=${DRAKKAR_CACHE:-$HOME/.cache/drakkar}
VENDOR=$ROOT/Vendor
STAMP=$VENDOR/GhosttyKit.commit
PATCH_DIR=$ROOT/Patches/ghostty
PATCHES_ID=$( (cat "$PATCH_DIR"/*.patch 2>/dev/null || true) | shasum | cut -c1-12)
BUILD_ID=$(printf '%s %s\n' "$ZIG_VERSION" "$ZIG_BUILD_FLAGS" | shasum | cut -c1-8)
WANT="$GHOSTTY_COMMIT $PATCHES_ID $BUILD_ID $XCFRAMEWORK_TARGET"
ARTIFACT=$CACHE/artifacts/$(echo "$WANT" | tr ' ' '-')

up_to_date() {
  [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ] && [ -d "$VENDOR/GhosttyKit.xcframework" ]
}

if up_to_date; then
  echo "GhosttyKit is up to date ($WANT)"
  exit 0
fi

# The Ghostty clone, Zig, the artifacts and the main checkout's Vendor are
# shared: everything below runs under a kernel lock on fd 9, which the system
# drops when this process ends, however it ends. Children that may outlive a
# step (git's background gc) get fd 9 closed.
mkdir -p "$CACHE"
exec 9>>"$CACHE/build.lock"
if ! lockf -s -t 0 9; then
  echo "Waiting for another GhosttyKit build…"
  lockf -s 9
fi

# The run that held the lock may have produced exactly this build.
if up_to_date; then
  echo "GhosttyKit is up to date ($WANT)"
  exit 0
fi

# A git worktree links Vendor to the main checkout's when that has the same
# build: the files Package.swift falls back to, without a 130 MB copy.
COMMON=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
MAIN=${COMMON%/.git}
if [ -n "$COMMON" ] && [ "$MAIN" != "$ROOT" ]; then
  if [ ! -e "$VENDOR" ] && [ ! -L "$VENDOR" ] && [ -f "$MAIN/Vendor/GhosttyKit.commit" ] \
    && [ "$(cat "$MAIN/Vendor/GhosttyKit.commit")" = "$WANT" ]; then
    # -n: never follow an existing link and create a link inside its target.
    ln -sn "$MAIN/Vendor" "$VENDOR"
    echo "GhosttyKit linked from the main checkout ($WANT)"
    exit 0
  fi
  # A different build goes into a Vendor of the worktree's own: drop the link
  # (never write through it).
  if [ -L "$VENDOR" ]; then rm "$VENDOR"; fi
  # A manifest SwiftPM evaluated here before Vendor existed points at the main
  # checkout's GhosttyKit, and SwiftPM keeps it by the manifest's text, not by
  # what is on disk. Its cache serves every package on this Mac: only this
  # package's manifests that took that fallback go.
  MANIFESTS=$HOME/Library/Caches/org.swift.swiftpm/manifests/manifest.db
  if [ -f "$MANIFESTS" ]; then
    manifest=$(printf '%s' "$ROOT/Package.swift" | sed "s/'/''/g")
    if ! sqlite3 -cmd '.timeout 10000' "$MANIFESTS" "DELETE FROM MANIFEST_CACHE
      WHERE instr(CAST(value AS TEXT), '$manifest') > 0
      AND instr(CAST(value AS TEXT), '../../../Vendor/GhosttyKit.xcframework') > 0;"; then
      echo "Could not drop the cached manifests of $ROOT: swift package purge-cache drops every package's." >&2
      exit 1
    fi
  fi
fi

if [ ! -d "$ARTIFACT/GhosttyKit.xcframework" ]; then
  ZIG_DIR=$CACHE/zig-aarch64-macos-$ZIG_VERSION
  ZIG=$ZIG_DIR/zig
  if [ ! -x "$ZIG" ]; then
    archive=$CACHE/zig-$ZIG_VERSION.tar.xz
    curl -fsSL -o "$archive" "https://ziglang.org/download/$ZIG_VERSION/zig-aarch64-macos-$ZIG_VERSION.tar.xz"
    if ! echo "$ZIG_SHA256  $archive" | shasum -a 256 -c -s; then
      rm -f "$archive"
      echo "Zig $ZIG_VERSION archive does not match ZIG_SHA256" >&2
      exit 1
    fi
    # Unpacked aside and moved in whole: a half-extracted Zig never counts as installed.
    unpacked=$CACHE/zig-$ZIG_VERSION.partial
    rm -rf "$unpacked"
    mkdir -p "$unpacked"
    tar -xJf "$archive" -C "$unpacked"
    rm -rf "$ZIG_DIR"
    mv "$unpacked/zig-aarch64-macos-$ZIG_VERSION" "$ZIG_DIR"
    rm -rf "$unpacked" "$archive"
  fi

  SRC=$CACHE/ghostty
  if [ ! -d "$SRC/.git" ]; then
    git clone --quiet --filter=blob:none https://github.com/ghostty-org/ghostty.git "$SRC" 9>&-
  fi
  git -C "$SRC" fetch --quiet origin "$GHOSTTY_COMMIT" 9>&-
  git -C "$SRC" checkout --quiet --force --detach "$GHOSTTY_COMMIT" 9>&-
  git -C "$SRC" clean --quiet -fd src 9>&-
  for patch in "$PATCH_DIR"/*.patch; do
    [ -e "$patch" ] || continue
    git -C "$SRC" apply "$patch" 9>&-
  done

  # shellcheck disable=SC2086 # the flags are meant to split
  (cd "$SRC" && "$ZIG" build $ZIG_BUILD_FLAGS -Dxcframework-target="$XCFRAMEWORK_TARGET") 9>&-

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
  cp -Rp "$ARTIFACT/$part" "$VENDOR/$part.new"
  rm -rf "${VENDOR:?}/$part"
  mv "$VENDOR/$part.new" "$VENDOR/$part"
done
echo "$WANT" >"$STAMP"
echo "GhosttyKit ready ($WANT)"
