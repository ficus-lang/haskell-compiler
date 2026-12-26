#!/bin/bash
# test.sh WORK -- the plugin itself: builds it into WORK/held-dist, compiles test/Main.hs with and without it (Core lint on), runs each case
set -e
W=$(realpath "$1"); cd "$(dirname "$0")"
cabal build -j1 --offline --builddir="$W/held-dist" held-plugin > "$W/held-test.log" 2>&1 || { tail -40 "$W/held-test.log"; exit 1; }
DB=$(ls -d "$W"/held-dist/packagedb/ghc-*); T=$W/held-test; rm -rf "$T"; mkdir -p "$T"
for level in -O0 -O1; do
  ghc -v0 $level -outputdir "$T/p$level" -o "$T/plain$level" test/Main.hs
  ghc -v0 $level -dcore-lint -package-db "$DB" -plugin-package held-plugin -package held-plugin -fplugin=HeldPlugin -outputdir "$T/h$level" -o "$T/held$level" test/Main.hs
  n=0; bad=0
  for want in $("$T/plain$level"); do
    a=$("$T/plain$level" $n 2>&1) || true; h=$("$T/held$level" $n 2>&1) || true
    case $want in held) [[ $a != *held* && $h == *held* ]] || { echo "FAIL $level case $n: $a / $h"; bad=1; } ;; *) [ "$a" = "$h" ] || { echo "FAIL $level case $n: $a / $h"; bad=1; } ;; esac
    n=$((n + 1))
  done
  [ $bad = 0 ] && echo "ok $level: $n cases"
done
