# own.sh: the compiler's own C with the rule of KNOWN-CLO off and on (nq step run:docs/notes/KNOWN-CLO/own.sh; it holds the gate lock).
# Sizes of the C and the executables, and three runs of each self-hosted compiler: cycles, instructions, peak memory. Result: OUT/e1.json
OUT=${OUT:-/home/gordon/claude-tmp/knownclo-own}
rm -rf "$OUT"; mkdir -p "$OUT"
python3 bench/clo-ret/e1.py --compiler "$(cabal list-bin exe:fmn)" --off FIRMIANA_NO_KNOWN_CAPS --work "$OUT" > "$OUT/log" 2>&1; rc=$?
grep -E '^(off|on)' "$OUT/log" | cut -c1-300
[ $rc = 0 ] || tail -5 "$OUT/log"
rm -rf "$OUT"/run "$OUT"/stage1/lib
exit $rc
