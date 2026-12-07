#!/bin/bash
# DIST-static: builds a fully static, stripped Linux x86_64 `ficus` (Alpine, musl) with podman, from the committed HEAD.
# usage: scripts/dist-static.sh [OUT_DIR]      (default: ./dist-out/static; writes OUT_DIR/ficus)
# FICUS_STATIC_WORK keeps the source copy, the cabal store and the index between runs (default ./dist-out/static-work).
# Pack it with: FICUS_BIN=OUT_DIR/ficus scripts/dist.sh
# Also writes OUT_DIR/ficus-relink.tar.gz (object files, dependency libraries, relink.sh): what the GMP offer in
# THIRD-PARTY-NOTICES promises. Keep it with every tarball you send; it does not go into the tarball.
# The versions come from cabal.project.freeze, which is read as it is; static linking is only a command line flag.
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
OUT=$(realpath -m "${1:-$R/dist-out/static}")
WORK=$(realpath -m "${FICUS_STATIC_WORK:-$R/dist-out/static-work}")
IMAGE=localhost/ficus-static-build:ghc-9.10.3

avail=$(awk '/^MemAvailable:/ { print int($2 / 1048576) }' /proc/meminfo)
[ "$avail" -ge 8 ] || { echo "dist-static.sh: ${avail} GB of memory available, 8 needed" >&2; exit 1; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || echo "dist-static.sh: note: uncommitted changes are NOT built" >&2

podman build --memory=12g -t "$IMAGE" -f scripts/Containerfile.static "$R/scripts"

# a fresh copy of the committed source (no dist-newstyle, no elm-stuff of the host)
rm -rf "$WORK/src"; mkdir -p "$WORK/src" "$WORK/cabal" "$OUT"
git archive HEAD | tar -x -C "$WORK/src"

# no git inside the build: Ficus.BuildInfo takes these
# set both to stamp another commit when HEAD differs from it in the packing scripts only
FICUS_BUILD_COMMIT=${FICUS_BUILD_COMMIT:-$(git rev-parse --short=8 HEAD)}
FICUS_BUILD_DATE=${FICUS_BUILD_DATE:-$(git log -1 --format=%cs)}

# the build directory is inside the container, so ficus itself is compiled afresh; the dependencies are kept in WORK.
# The reactor front end is compiled by Template Haskell during the build and downloads its Elm packages (FICUS_HOME).
podman run --rm --memory=12g --memory-swap=12g \
  -v "$WORK/src:/build/src:Z" -v "$WORK/cabal:/build/cabal:Z" -v "$OUT:/build/out:Z" \
  -e FICUS_BUILD_COMMIT="$FICUS_BUILD_COMMIT" -e FICUS_BUILD_DATE="$FICUS_BUILD_DATE" \
  -e FICUS_HOME=/build/cabal/ficus-home -w /build/src "$IMAGE" bash -euc '
    state=$(sed -n "s/^index-state: hackage.haskell.org //p" cabal.project.freeze)
    [ -e /build/cabal/packages/hackage.haskell.org/01-index.tar ] || cabal update "hackage.haskell.org,$state"
    flags="--builddir=/build/dist --enable-executable-static"
    # the one thing a static musl link lacks: see scripts/static-sendfile64.c
    gcc -O2 -Wall -Werror -c scripts/static-sendfile64.c -o /build/sendfile64.o
    cabal -j1 build exe:ficus $flags --ghc-options="-optl/build/sendfile64.o +RTS -M6g -RTS"
    bin=$(cabal list-bin $flags exe:ficus)
    strip -o /build/out/ficus "$bin"
    echo "unstripped: $(stat -c %s "$bin") bytes, stripped: $(stat -c %s /build/out/ficus) bytes"
    file /build/out/ficus
    perl scripts/static-relink-kit.pl /build/dist "$bin"
  '
echo "$OUT/ficus"
