#!/bin/sh
# jsc/identity.sh NEW [REF...] -- JS-a gate: Elm-only programs compile to the same JavaScript, byte for byte, with NEW as with each REF
# (default: bin/elm0193 and bin/elmficR1): the jsid fixtures (firmiana-tests/jsid.sh, dev and --optimize) and the entry modules of the
# applications of corpus/apps (the first 3 per application, as elmdiff picks them; dev and --optimize; packages from
# elm-home-difftest-apps; elm-version set to 0.19.3 in a copy). COMPAT-2: the intended differences of jsid-expect.txt are
# counted as "listed" (jsid_diff.py). Run from the worktree. Exit status 1 on any difference or a build that fails with one compiler only.
set -u
here=$(cd "$(dirname "$0")" && pwd); R=$(cd "$here/../.." && pwd); W=$(cd "$R/.." && pwd)
NEW=$(realpath "$1"); shift
[ $# -gt 0 ] || set -- "$W/bin/elm0193" "$W/bin/elmficR1"
S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-/tmp}/jscid.XXXXXX"); trap 'rm -rf "$S"' EXIT
bad=0
for REF in "$@"; do
  REF=$(realpath "$REF"); n=$(basename "$REF")
  mkdir -p "$S/$n/h"; cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$S/$n/h/"
  echo "=== jsid vs $n"; "$R/firmiana-tests/jsid.sh" "$REF" "$NEW" "$S/$n/h" "$S/$n/jw" > "$S/$n/jsid.txt" 2>&1 || bad=1; tail -1 "$S/$n/jsid.txt"
  grep DIFF "$S/$n/jsid.txt"
  echo "=== corpus apps vs $n"
  mkdir -p "$S/$n/ha"; cp -r --reflink=auto "$W/elm-home-difftest-apps/0.19.3" "$S/$n/ha/"
  same=0; diff=0; listed=0
  for app in "$W"/corpus/apps/*/; do
    a=$(basename "$app"); rm -rf "$S/$n/app"; cp -r --reflink=auto "$app" "$S/$n/app"; rm -rf "$S/$n/app/elm-stuff"
    sed -i 's/"elm-version": *"0\.19\.[0-9]"/"elm-version": "0.19.3"/' "$S/$n/app/elm.json"     # as elmdiff patches it
    for f in $(cd "$W" && python3 -c "import sys; sys.path.insert(0, 'elmdiff'); import elmdiff; print(' '.join(elmdiff.app_entries('$app', 3)))"); do
      for mode in "" "--optimize"; do
        (cd "$S/$n/app" && rm -rf elm-stuff a.js b.js
         # DBG-1: elm0193 writes the packages' artifacts.dat first: a reference older than CACHE-1 (elmficR1) compiles a kernel
         # package from source to invalid JavaScript ($: 'a0, in elm/virtual-dom) when the shared cache has no artifacts.dat
         ELM_HOME="$S/$n/ha" "$W/bin/elm0193" make "$f" --output=prime.js >/dev/null 2>&1; rm -rf elm-stuff prime.js
         ELM_HOME="$S/$n/ha" FIRMIANA_HOME="$S/$n/ha" "$REF" make "$f" $mode --output=a.js >/dev/null 2>&1; rm -rf elm-stuff
         ELM_HOME="$S/$n/ha" FIRMIANA_HOME="$S/$n/ha" "$NEW" make "$f" $mode --output=b.js >/dev/null 2>&1)
        if [ ! -e "$S/$n/app/a.js" ] && [ ! -e "$S/$n/app/b.js" ]; then echo "both fail $a $f $mode (not counted)"
        elif [ -s "$S/$n/app/a.js" ] && cmp -s "$S/$n/app/a.js" "$S/$n/app/b.js"; then same=$((same+1))
        elif why=$(python3 "$here/../jsid_diff.py" has "apps/$a/$f" "${mode:-dev}" "$S/$n/app/a.js" "$S/$n/app/b.js"); then listed=$((listed+1)); echo "listed $a $f $mode: $why"
        else diff=$((diff+1)); echo "DIFF $a $f $mode"; fi
      done
    done
  done
  echo "apps JS identity vs $n: $same identical, $diff different, $listed listed"; [ "$diff" = 0 ] || bad=1
done
[ "$bad" = 0 ] && echo "jsc identity: all identical" || echo "jsc identity: 1 failed"
exit $bad
