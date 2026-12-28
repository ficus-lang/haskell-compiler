# time.sh: the cycles of INLINE-1 (nq step run:bench/inline1/time.sh; it holds the gate lock). About half an hour.
#   [K=24] [ONLY="reverse-complement"] [BIN=elmficINLINE1] [OUT=DIR] sh bench/inline1/time.sh
# The C of each program of bench/perf4 that INLINE-1 changes, from one compiler: `on`, and `off` with FIRMIANA_NO_CONSTLET=1 and
# FIRMIANA_NO_MAPINLINE=1 (then it is the C of the compiler before it); K layouts of each (bench/layouts), 3 rounds in random order; gcc and
# Fedora's clang. A program whose C is the same is an error. For the five parser programs also `a`, gcc only: `on` with `static inline` on the
# functions with a struct argument or result (request 13, bench/perf4/inline.py). Result: a table for each C compiler, and OUT/*.json
K=${K:-24}; ONLY=${ONLY:-reverse-complement map-table text_stats deriv pagesieve calc calc-adapted parse_json unify}
RULE=" calc calc-adapted parse_json parse_json-adapted unify "
R=$(cd "$(dirname "$0")/../.." && pwd); W=$(dirname "$R")
case ${BIN:=elmficINLINE1} in /*) ;; *) BIN=$W/bin/$BIN;; esac
OUT=${OUT:-/home/gordon/claude-tmp/inline1-time}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout"
die() { echo "FAIL time.sh: $*"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT/x" || exit 1
cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$OUT/home" || exit 1
unset FIRMIANA_HOME FIRMIANA_NO_CONSTLET FIRMIANA_NO_MAPINLINE; export ELM_HOME="$OUT/home" PYTHONDONTWRITEBYTECODE=1
echo "start $(date '+%F %T') load $(cut -d' ' -f1-3 /proc/loadavg); $("$BIN" version 2>&1 | head -1); $(gcc --version | head -1); $(/usr/bin/clang --version | head -1)"
for v in on off; do mkdir -p "$OUT/$v/bench"; cp -r "$R/bench/morphic" "$R/bench/clbg" "$R/bench/pagesieve" "$OUT/$v/bench/"; done     # elm-stuff stays out of the worktree
for v in on off; do cp -r "$R/bench/clbg/reverse-complement" "$OUT/$v/bench/clbg/map-table"; rm -rf "$OUT/$v/bench/clbg/map-table/elm-stuff"; cp "$R/bench/perf4/repro/map-table.fmn" "$OUT/$v/bench/clbg/map-table/src/Main.fmn"; done
FILES=; FILESA=
for p in $ONLY; do
  d=bench/morphic/$p; m=Main; q=m-$p
  case $p in reverse-complement) d=bench/clbg/$p; q=$p;; pagesieve) d=bench/$p; m=PageSieve; q=$p;; map-table) d=bench/clbg/$p; q=;; esac
  # arguments and stdin: the sizes of bench/perf4/measure.py
  python3 - "$R/bench/perf4" "$OUT" "$p" "$q" <<'P' || die "$p: no case"
import json, shutil, sys
sys.path.insert(0, sys.argv[1])
import measure
out, p, q = sys.argv[2:]
args, stdin = measure.SIZES[q] if q else (["8000"], None)
case = {"program": p, "args": args}
if stdin: shutil.copy(measure.stdin_file(stdin, out), "%s/%s.in" % (out, p)); case["stdin"] = p + ".in"
json.dump({p: case}, open("%s/%s.json" % (out, p), "w"))
P
  for v in on off; do
    no=; [ $v = off ] && no=1
    (cd "$OUT/$v/$d" && FIRMIANA_NO_CONSTLET=$no FIRMIANA_NO_MAPINLINE=$no $CAP 300 "$BIN" make src/$m.fmn --optimize --output="$OUT/$p-$v.c") > "$OUT/$p-$v.log" 2>&1 || die "$p does not compile: $OUT/$p-$v.log"
  done
  cmp -s "$OUT/$p-on.c" "$OUT/$p-off.c" && die "$p: the C is the same with the rules on and off"
  FILES="$FILES $p:off=$OUT/$p-off.c $p:on=$OUT/$p-on.c"
  case $RULE in *" $p "*) python3 "$R/bench/perf4/inline.py" a "$OUT/$p-on.c" "$OUT/$p-a.c" > /dev/null || die "inline.py"; FILESA="$FILESA $p:a=$OUT/$p-a.c";; esac
done
$CAP 2400 python3 "$R/bench/layouts/build.py" -o "$OUT/x" -k "$K" -j 2 --cc gcc --cc /usr/bin/clang $FILES > "$OUT/build.log" 2>&1 || { tail -5 "$OUT/build.log"; die "build.py"; }
[ -z "$FILESA" ] || $CAP 1200 python3 "$R/bench/layouts/build.py" -o "$OUT/x" -k "$K" -j 2 --cc gcc $FILESA > "$OUT/builda.log" 2>&1 || { tail -5 "$OUT/builda.log"; die "build.py, rule a"; }
echo "built $(date '+%T') load $(cut -d' ' -f1-3 /proc/loadavg)"
for cc in gcc clang; do
  for p in $ONLY; do
    vs="off.$cc on.$cc"
    case $cc$RULE in gcc*" $p "*) [ -e "$OUT/x/$p.a.gcc.0" ] && vs="$vs a.gcc"; [ -e "$OUT/x/$p.a.0" ] && vs="$vs a";; esac
    $CAP 1800 python3 "$R/bench/layouts/bench.py" "$OUT/x" "$OUT/$p.json" $vs --json "$OUT/$p.$cc.json" > "$OUT/$p.$cc.txt" 2>&1 || { tail -5 "$OUT/$p.$cc.txt"; die "$p $cc"; }
    grep median "$OUT/$p.$cc.txt" | sed 's/ layouts .*//'     # each against `off`: median cycles, spread of the layouts, instructions
  done
done
echo "end $(date '+%F %T') load $(cut -d' ' -f1-3 /proc/loadavg)"
rm -rf "$OUT/x" "$OUT/home" "$OUT/on" "$OUT/off"
