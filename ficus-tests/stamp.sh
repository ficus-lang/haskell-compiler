#!/bin/sh
# INTEG-1: run before `cabal build`: writes compiler/src/Ficus/build-stamp.txt (git HEAD + a hash of the tracked changes) when it
# changed, so that cabal (extra-source-files) starts ghc and Ficus.BuildInfo is recompiled: `ficus --version` then shows the new commit.
cd "$(dirname "$0")/.." || exit 1
f=compiler/src/Ficus/build-stamp.txt
new="$(git rev-parse HEAD 2>/dev/null) $( (git diff HEAD -- . ':!compiler/src/Ficus/BuildInfo.hs' 2>/dev/null) | sha1sum | cut -c1-16)"
[ "$(cat $f 2>/dev/null)" = "$new" ] || echo "$new" > $f
