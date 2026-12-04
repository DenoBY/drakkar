#!/bin/sh
# Builds libghostty-vt, Ghostty's headless VT emulator, as a static library for Linux musl: the one
# drakkar-host links for its terminal sessions.
#
#   Scripts/build_ghostty_vt.sh <aarch64|x86_64> [musl|gnu]
#
# Pinned apart from GhosttyKit: the host's screen snapshot needs the VT formatter of libghostty-vt
# 1.0, while GhosttyKit's commit formats blank cells, erased backgrounds and trailing blank rows
# wrongly. No Patches/ghostty: they touch the renderer, Surface and search, not the parser or the
# formatter.
#
# Needs curl and Docker, on macOS or Linux. The source archive is downloaded here, through the
# environment's proxy, and checked; Zig and the build run in Docker. Zig cross-compiles, so either
# architecture builds on either host; a library for the host's own architecture is also linked into
# a small C check and run. The result is .build/ghostty-vt/<arch>/lib/libghostty-vt.a and
# include/ghostty/; a Swift target links it with -Xcc -I<dir>/include -Xlinker -L<dir>/lib. musl, the
# default, is for drakkar-host; gnu, in .build/ghostty-vt/<arch>-gnu, for the host's tests on a glibc
# toolchain (its check is built, not run: the build runs on Alpine).
# Docker's layer cache keys the build on the archive, Zig and flags, so a second run takes seconds.
set -eu

# GHOSTTY_VT_COMMIT and its archive's shasum, its Zig (GHOSTTY_VT_ZIG_*: the Zig that runs is the build host's
# architecture) and ALPINE_IMAGE.
# shellcheck source=Scripts/pins.env
. "$(dirname "$0")/pins.env"
ZIG_BUILD_FLAGS="-Demit-lib-vt -Doptimize=ReleaseSmall"

case "${1:-}" in
  aarch64 | x86_64) ARCH=$1 ;;
  *)
    echo "usage: $0 <aarch64|x86_64> [musl|gnu]" >&2
    exit 2
    ;;
esac
case "${2:-musl}" in
  musl) LIBC=musl STATIC=-static SUFFIX= ;;
  gnu) LIBC=gnu STATIC= SUFFIX=-gnu ;;
  *)
    echo "usage: $0 <aarch64|x86_64> [musl|gnu]" >&2
    exit 2
    ;;
esac

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/.build/ghostty-vt/$ARCH$SUFFIX
CACHE=${DRAKKAR_CACHE:-$HOME/.cache/drakkar}
case "$(uname -m)" in
  arm64 | aarch64) NATIVE=aarch64 ;;
  *) NATIVE=x86_64 ;;
esac

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# What the library is built from: when the folder says the same, it is reused without Docker (CI restores it).
WANT="$GHOSTTY_VT_COMMIT $GHOSTTY_VT_ZIG_VERSION $ZIG_BUILD_FLAGS $ARCH-linux-$LIBC $(sha256 "$0")"
if [ -f "$OUT/.built" ] && [ "$(cat "$OUT/.built")" = "$WANT" ]; then
  echo "libghostty-vt $GHOSTTY_VT_COMMIT for $ARCH-linux-$LIBC is up to date: $OUT"
  exit 0
fi

# The build context holds the source archive alone.
CONTEXT=$CACHE/ghostty-vt-$GHOSTTY_VT_COMMIT
ARCHIVE=$CONTEXT/ghostty.tar.gz
if [ ! -f "$ARCHIVE" ]; then
  mkdir -p "$CONTEXT"
  curl -fsSL --retry 3 -o "$ARCHIVE.partial" \
    "https://codeload.github.com/ghostty-org/ghostty/tar.gz/$GHOSTTY_VT_COMMIT"
  if [ "$(sha256 "$ARCHIVE.partial")" != "$GHOSTTY_VT_SHA256" ]; then
    rm -f "$ARCHIVE.partial"
    echo "The Ghostty $GHOSTTY_VT_COMMIT archive does not match GHOSTTY_VT_SHA256" >&2
    exit 1
  fi
  mv "$ARCHIVE.partial" "$ARCHIVE"
fi

# Assembled next to its final place and renamed: an interrupted build never passes for a finished one. The partial
# folder is this run's own: builds of the host for two binaries at once, as a test run makes, each run this script.
PARTIAL=$OUT.partial.$$
trap 'rm -rf "$PARTIAL"' EXIT
docker build \
  --build-arg TARGET="$ARCH-linux-$LIBC" \
  --build-arg STATIC="$STATIC" \
  --build-arg ZIG_BUILD_FLAGS="$ZIG_BUILD_FLAGS" \
  --build-arg RUN_CHECK="$([ "$ARCH" = "$NATIVE" ] && [ "$LIBC" = musl ] && echo 1 || echo 0)" \
  --output type=local,dest="$PARTIAL" \
  -f - "$CONTEXT" <<EOF
ARG BUILDARCH
FROM $ALPINE_IMAGE AS zig-arm64
ADD --checksum=sha256:$GHOSTTY_VT_ZIG_AARCH64_SHA256 https://ziglang.org/download/$GHOSTTY_VT_ZIG_VERSION/zig-aarch64-linux-$GHOSTTY_VT_ZIG_VERSION.tar.xz /zig.tar.xz

FROM $ALPINE_IMAGE AS zig-amd64
ADD --checksum=sha256:$GHOSTTY_VT_ZIG_X86_64_SHA256 https://ziglang.org/download/$GHOSTTY_VT_ZIG_VERSION/zig-x86_64-linux-$GHOSTTY_VT_ZIG_VERSION.tar.xz /zig.tar.xz

FROM zig-\${BUILDARCH} AS build
RUN mkdir /zig && tar -xJf /zig.tar.xz -C /zig --strip-components=1 && rm /zig.tar.xz
# A local archive is unpacked by ADD.
ADD ghostty.tar.gz /src/
ARG TARGET
ARG ZIG_BUILD_FLAGS
# An explicit target also keeps Zig off -mcpu=native: the library runs on any CPU of the architecture.
RUN --mount=type=cache,target=/root/.cache/zig cd /src/ghostty-$GHOSTTY_VT_COMMIT \\
  && /zig/zig build \$ZIG_BUILD_FLAGS -Dtarget=\$TARGET --prefix /out \\
  && rm -rf /out/lib/*.so* /out/lib/pkgconfig /out/lib/cmake /out/share
# An executable, static for musl, that feeds a terminal VT and formats it back with the snapshot's options:
# the archive links on its own, and the formatter restores the text and the modes.
COPY <<'CHECK' /check.c
#include <ghostty/vt.h>
#include <stdio.h>
#include <string.h>
int main(void) {
  GhosttyTerminal t;
  if (ghostty_terminal_new(NULL, &t, 80, 24) != GHOSTTY_SUCCESS) return 1;
  const char in[] = "\x1b[1mbold\x1b[0m plain\r\n\x1b[?2004h";
  ghostty_terminal_vt_write(t, (const uint8_t *)in, sizeof in - 1);
  GhosttyFormatter f;
  if (ghostty_formatter_terminal_new(NULL, &f, t) != GHOSTTY_SUCCESS) return 2;
  GhosttyFormatterFormat emit = GHOSTTY_FORMATTER_FORMAT_VT;
  bool trim = false;
  GhosttyFormatterExtras extras = GHOSTTY_FORMATTER_EXTRAS_ALL & ~GHOSTTY_FORMATTER_EXTRA_PALETTE;
  ghostty_formatter_set(f, GHOSTTY_FORMATTER_OPT_EMIT, &emit);
  ghostty_formatter_set(f, GHOSTTY_FORMATTER_OPT_TRIM, &trim);
  ghostty_formatter_set(f, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras);
  uint8_t *out = NULL;
  size_t len = 0;
  if (ghostty_formatter_format_alloc(f, NULL, &out, &len) != GHOSTTY_SUCCESS) return 3;
  int ok = memmem(out, len, "bold", 4) && memmem(out, len, "\x1b[?2004h", 8);
  ghostty_free(NULL, out, len);
  ghostty_formatter_free(f);
  ghostty_terminal_free(t);
  puts(ok ? "libghostty-vt check: ok" : "libghostty-vt check: unexpected output");
  return ok ? 0 : 4;
}
CHECK
ARG RUN_CHECK
ARG STATIC
RUN /zig/zig cc -target \$TARGET \$STATIC -O2 -I/out/include -o /check /check.c /out/lib/libghostty-vt.a \\
  && if [ "\$RUN_CHECK" = 1 ]; then /check; fi

FROM scratch
COPY --from=build /out /
EOF
# Docker leaves the folder 0700, and on Linux the containers that mount it run as another user.
chmod 755 "$PARTIAL"
echo "$WANT" >"$PARTIAL/.built"
# The same library stays where it is: another build may have it mounted into its container right now, and would find
# the folder empty while it is replaced. One run at a time compares and replaces: two runs that both found no library
# would each put theirs in place, the second inside the first's folder, and every run after them would find that
# folder different and replace it under the builds that have it mounted. The lock goes when this script ends.
exec 9>>"$OUT.lock"
if command -v flock >/dev/null; then flock 9; else lockf -s 9; fi
if ! diff -r "$PARTIAL" "$OUT" >/dev/null 2>&1; then
  rm -rf "$OUT"
  mv "$PARTIAL" "$OUT"
fi
echo "libghostty-vt $GHOSTTY_VT_COMMIT for $ARCH-linux-$LIBC: $OUT ($(wc -c <"$OUT/lib/libghostty-vt.a" | tr -d ' ') bytes)"
