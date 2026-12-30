#!/bin/sh
# INTEG-41: bin/elmficINTEG41-self = our own source through t5, compiled by the compiler that this nq job built (NAME-elm in the main tree's
# nq/bin) under FMN_STRICT_CHECKS=1, then gcc with the flags of ccflags.py (as elmficINTEG40-self). The cost lines also count
# bin/elmficINTEG40-self on the same input (COMPAT-FIX2 case 5, Rc.Base.neededAfter, keeps some values alive longer and may cost reuse).
# A run: step of nq: started in the worktree, under the exclusive lock.
set -e
R=$(pwd); W=$(cd "$R/.." && pwd); C=$W/ficcus-haskell-compiler/nq/bin/firmiana-post-59-elm; D=$(mktemp -d /home/gordon/claude-tmp/integ41self-XXXXXX)
HEAD=$(git rev-parse --short=9 HEAD)
export FMN_STRICT_CHECKS=1
cap() { systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout "$@"; }
sh firmiana-tests/stamp.sh
echo "== hie $(date +%T)"; cap 5400 cabal -j1 --offline --builddir="$D/hie-dist" build exe:fmn --flags="+persistent-types +sequential" --ghc-options="-O0 -fwrite-ide-info -hiedir=$D/hie +RTS -M6g -RTS" > "$D/hie.log" 2>&1 || { tail -30 "$D/hie.log"; exit 1; }
echo "== t5 $(date +%T)"; ( cd firmiana-tools/t5 && cap 3600 cabal build -j1 --offline exe:t5 --ghc-options="+RTS -M6g -RTS" > "$D/t5.log" 2>&1 ) || { tail -30 "$D/t5.log"; exit 1; }
T5=$(cd firmiana-tools/t5 && cabal list-bin --offline exe:t5 | tail -1)
echo "== e1build $(date +%T)"; TMPDIR="$D" python3 firmiana-tests/t5/e1build.py --compiler "$C" --t5 "$T5" --hie "$D/hie" --work "$D/e1"
O=$W/bin/elmficINTEG41-self
cp "$D/e1/project/firmiana-e1" "$O"; "$O" version
echo "elmficINTEG41-self: the self-hosted compiler of integ/dec41 $HEAD (HIE files and t5 of $HEAD, e1build.py, C made by the compiler that nq job firmiana-post-59 built, under FMN_STRICT_CHECKS=1, gcc -O2 -fno-strict-aliasing in several files); $(date +%F); sha256 $(sha256sum "$O" | cut -c1-16)" >> "$W/bin/BUILDS.txt"
echo "== cost $(date +%T)"; mkdir -p "$D/home"; cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$D/home/"
ALSO=; [ ! -x "$W/bin/elmficINTEG40-self" ] || ALSO="--also integ40=$W/bin/elmficINTEG40-self"
TMPDIR="$D" python3 firmiana-tests/alias/selfcost.py --work "$D/e1" --elm-home "$D/home" $ALSO
rm -rf "$D"
echo "== done $(date +%T)"
