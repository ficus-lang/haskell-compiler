#!/bin/sh
# COMPAT-measure2: the whole run, as an nq job (run:firmiana-tools/compat-measure/run.sh) or by hand from the worktree: the
# self-test, then 2 shards at a time (each program under its own 10 GB cap, measure.py), then the summary. Resumes: programs with
# a result are skipped, but only results of the same compiler and tool (OUT/stamp; others are moved aside). Inputs are pinned.
set -eu
WT=$(pwd); WS=$(dirname "$WT"); T=$WT/firmiana-tools/compat-measure; OUT=${OUT:-$WS/results/compat-measure2}
OLD=$WS/results/compat-measure                     # December's run: its seconds divide the programs between the shards
S=${S:-/home/gordon/claude-tmp/cmeasure2}
FMN_COMMIT=83f1238c4; FMN_SHA=e5bdefcc99539c8b580e8e5259df38d25ca90ced1a150776294b92b9d73389a5
export PATH="$HOME/.local/node-linux-x64/bin:$PATH" WASI_SDK_PATH="${WASI_SDK_PATH:-/opt/wasi-sdk}" TMPDIR="$S/tmp"
cap() { secs=$1; shift; systemd-run --user --scope --quiet -p MemoryMax=10G -p MemorySwapMax=0 -- timeout "$secs" "$@"; }
mkdir -p "$S/tmp" "$OUT"

# the compiler: a copy in the state folder (bin/elmficHead moves with a push); bin/elmficH83f1238c is the same file
if [ ! -x "$S/prefix/bin/fmn" ]; then
  mkdir -p "$S/prefix/bin" "$S/prefix/share/firmiana"
  cp "$WS/bin/elmficH83f1238c" "$S/prefix/bin/fmn"
fi
echo "$FMN_SHA  $S/prefix/bin/fmn" | sha256sum -c --quiet
[ -d "$S/prefix/share/firmiana/gui-native" ] || cp -r "$WS/gui-host/build/gui-native" "$S/prefix/share/firmiana/"
if [ ! -d "$S/home/0.19.3" ]; then
  mkdir -p "$S/home"; cp -r --reflink=auto "$WS/elm-home-difftest/0.19.3" "$S/home/"
fi
if [ ! -d "$WT/firmiana-tools/dom/node_modules" ]; then
  cp -r --reflink=auto "$WS/ficcus-haskell-compiler-cmeasure/ficus-tools/dom/node_modules" "$WT/firmiana-tools/dom/"
fi
clone() {   # NAME URL COMMIT
  [ -d "$S/clones/$1" ] && return 0
  cap 300 git clone -q "$2" "$S/clones/$1"; git -C "$S/clones/$1" checkout -q "$3"
}
clone elm-lang https://github.com/elm/elm-lang.org.git 7bc45cd691a29cc370cafd0bed0938ad56e31247
clone guide https://github.com/evancz/guide.elm-lang.org.git 3069ee9175d86ca281a8872b6b671eb7a6b1433e
if [ ! -f "$OUT/programs.json" ] || [ ! -d "$S/guide" ]; then
  cap 300 python3 -B "$T/collect.py" --ws "$WS" --elm-lang "$S/clones/elm-lang" --guide "$S/clones/guide" --state "$S" --out "$OUT"
fi

# results of another compiler or another tool are not resumed
stamp=$(cd "$WT" && sha256sum "$S/prefix/bin/fmn" firmiana-tools/compat-measure/measure.py firmiana-tools/compat-measure/compare.py \
  firmiana-tools/compat-measure/normalize.mjs firmiana-tools/dom/drive.mjs firmiana-tests/jsid_diff.py | cut -c1-64 | sha256sum | cut -c1-64)
if [ "$(cat "$OUT/stamp" 2>/dev/null || true)" != "$stamp" ]; then
  if ls "$OUT"/results.jsonl "$OUT"/shard-*.jsonl >/dev/null 2>&1; then
    old=$OUT/old-$(date +%Y%m%d-%H%M%S); mkdir "$old"
    for f in "$OUT"/results.jsonl "$OUT"/shard-*.jsonl; do [ ! -f "$f" ] || mv "$f" "$old/"; done
  fi
  echo "$stamp" > "$OUT/stamp"
fi
printf '{"commit": "%s", "sha256": "%s"}\n' "$FMN_COMMIT" "$FMN_SHA" > "$OUT/compiler.json"

# the harness must be able to fail
cap 900 python3 -B "$T/selftest.py" --ws "$WS" --elm "$WS/bin/elm0193" --fmn "$S/prefix/bin/fmn" --state "$S"

shard() {   # I
  cap 43200 python3 -B "$T/measure.py" --ws "$WS" --elm "$WS/bin/elm0193" --fmn "$S/prefix/bin/fmn" \
    --state "$S" --out "$OUT" --resume --shard "$1/2" --weights "$OLD/results.jsonl" > "$S/shard-$1.log" 2>&1
}
rc=0
shard 1 & p1=$!
shard 2 & p2=$!
wait $p1 || { rc=$?; echo "shard 1 ended with $rc"; tail -5 "$S/shard-1.log"; }
wait $p2 || { rc=$?; echo "shard 2 ended with $rc"; tail -5 "$S/shard-2.log"; }
cap 300 python3 -B "$T/measure.py" --join --out "$OUT"
cap 300 python3 -B "$T/summarize.py" "$OUT"
exit $rc
