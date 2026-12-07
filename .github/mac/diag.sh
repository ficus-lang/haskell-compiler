#!/bin/bash
# MAC-1, temporary: why does the sanitizer build of a program that reads a closed stdin not end?
F=$1; R=$PWD
W=$(mktemp -d); mkdir -p "$W/src"; cp "$R/ficus-tests/io/cases/ioc-closed/Main.fic" "$W/src/"
python3 -c "import json,sys;sys.path.insert(0,'$R/ficus-tests/attach');import attach;json.dump(attach.elm_json([]),open('$W/elm.json','w'))"
cd "$W"
export FICUS_HOME="$R/elm-home-difftest/0.19.3"
"$F" make src/Main.fic --output=x.c --rc || exit 0
for san in none address undefined address,undefined; do
  flags="-std=c99 -ffp-contract=off -O1 -g -DFIC_STATS -DFIC_NO_POOL"
  [ $san = none ] || flags="$flags -fsanitize=$san"
  clang $flags -w x.c -o x-$san -lm || continue
  ASAN_OPTIONS=detect_leaks=0 ./x-$san 0<&- > out-$san 2>&1 &
  P=$!; sleep 8
  if kill -0 $P 2>/dev/null; then
    echo "== $san: HANGS"; lsof -p $P | grep -v ' txt ' ; sample $P 2 2>/dev/null | sed -n '/Call graph/,/Total number/p' | head -60; kill -9 $P
  else wait $P; echo "== $san: ends, exit $?"; fi
  head -20 out-$san
done
