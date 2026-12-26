#!/bin/sh
# elmselect.sh NEWELM ELM_HOME WORK : the package Confidenceman02/elm-select (corpus/pkgs) on a fresh copy, built with NEWELM and bin/elm0193
# (make --docs): both must succeed and give the same docs.json (the compat VERDICT_DIFF of D10 case 2225, fixed by fix/elm-mode: .elm follows Elm 0.19.3)
H=$(cd "$(dirname "$0")" && pwd); R=$(cd "$H/../../.." && pwd); SP_REPO=$H/../..; . "$H/../safepath.sh"
NEW=$(realpath "$1"); EH=$(realpath "$2"); WK=$(realpath -m "$3"); rc=0
for b in ref new; do
  d=$WK/$b; rm -rf "$d"; mkdir -p "$WK"; cp -r "$R/corpus/pkgs/Confidenceman02/elm-select" "$d"; rm -rf "$d/elm-stuff"
  if [ $b = ref ]; then e=$R/bin/elm0193; else e=$NEW; fi
  (cd "$d" && ELM_HOME=$EH "$SAFE" "$e" make --docs=docs.json > make.log 2>&1) || { echo "FAIL elm-select: $b compile"; tail -15 "$d/make.log"; rc=1; }
done
[ $rc -eq 0 ] && { cmp -s "$WK/ref/docs.json" "$WK/new/docs.json" && echo "ok   elm-select: accepted by both, docs.json identical" || { echo "FAIL elm-select: docs.json differs"; rc=1; }; }
exit $rc
