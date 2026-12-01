#!/bin/bash
# The serial regression gates of the compiler session (STAGE4-FIX1.md section 7). BIN=elmficNN [S=scratch dir] ficus-tests/gates.sh; takes about one hour (FIX2: step list unchanged, plus stringdiff).
W=$(cd "$(dirname "$0")/../.." && pwd); R=${R:-$(cd "$(dirname "$0")/.." && pwd)}      # A3: the worktree this script is in (it was the main checkout)
# GATES-speed2: gates.sh --affected [BASE]: only the steps that the files changed since BASE (default: the merge base with ficus)
# can affect, by ficus-tests/affected.map; gates.sh --steps "a b": only those steps. Both run a subset of this script (as nq does).
case ${1:-} in --affected|--steps)
  if [ "$1" = --affected ]; then GSTEPS=$(python3 $R/ficus-tests/affected.py steps --repo $R ${2:+--base $2}) || exit 2; else GSTEPS=${2:-}; fi
  echo "--- gates: steps: ${GSTEPS:-none}"; [ -n "$GSTEPS" ] || exit 0
  GSUB=$(mktemp "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/gates-subset.XXXXXX")
  python3 $R/ficus-tests/affected.py script --gates "$0" --steps "$GSTEPS" --w "$W" --r "$R" > "$GSUB" || exit 2
  bash "$GSUB"; rc=$?; rm -f "$GSUB"; exit $rc;;
esac
# Disk: every private ELM_HOME is a reflink copy where the file system has them (btrfs: no space used until a file is rewritten; a
# hard link would be unsafe, elm rewrites artifacts.dat in place), and everything the run made under $S is removed when it ends, also
# on an interrupt or a failure (trap). KEEP=1 keeps it (for a look at a failing step). A scratch directory given in S is emptied of
# what the run made, not removed.
KEEP=${KEEP:-}
ID_REF=${ID_REF:-$W/bin/elmficW11}     # W1: elmficW11 (the wasm32 runtime fixes change the embedded runtime of every program; w1_identity.py vs elmficEM1: 100 compiles, 0 differ beyond the runtime diff); before it elmficEM1. fix/elm-mode: elmficEM1 (.elm follows Elm 0.19.3; a3b-identity vs elmficH1 100 compiles 0 differ, JS 28/28 = elm0193); before it elmficH1. H1: the reference of a3b-identity (elmficH1 = ficus 05bc97f4, JS-a merged; identical to elmficR1 on the 100 compiles and JS 28/28; before H1 elmficR1; A3B_REF still overrides it)
# GATES-speed: a lock per step (ficus-tests/gatelock.sh: exclusive for the heavy steps, else shared, at most 4, with 8 GB available) instead of one lock for the run; gl_info names the C compilers
. $R/ficus-tests/gatelock.sh; gl_info
if [ -z "$S" ]; then S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/gates.XXXXXX"); OWN=1; fi
SP_REPO=$R; . $R/ficus-tests/safepath.sh     # R1 gates: SAFE = $FICUS_SAFE, $R/ficus-tools/safe, else $W/tools/safe
B=$W/bin/${BIN:-elmficN1}; G=$S/gates; mkdir -p $G; cd $W
case ${BIN:-} in /*) B=$BIN;; esac     # GATES-speed2: BIN may be an absolute path
cleanup() {
  if [ -n "$KEEP" ]; then echo "KEEP=1: $S kept ($(du -sh $S | cut -f1))"; return; fi
  rm -rf "$S"/h_* "$S"/gates "$S"/tcout "$S"/elmdiff80 "$S"/jh "$S"/jw "$S"/libw "$S"/rt_* "$S"/la "$S"/laid "$S"/em
  [ -n "$OWN" ] && rmdir "$S" 2>/dev/null
  echo "cleaned: $S"
}
trap cleanup EXIT
trap 'exit 143' TERM INT
fresh() { rm -rf $S/h_$1; mkdir -p $S/h_$1; cp -r --reflink=auto $W/elm-home-difftest/0.19.3 $S/h_$1/; echo $S/h_$1; }
step() { gl_step "$1"; echo "=== $1 $(date +%T)"; }
# GATES-identity: the reference of a3b-identity, t1a and dx0 is the build of the merge base with ficus (ficus-tests/idref.py, cached
# by commit under results/gatecache/refs/; built once, before the first step, under the exclusive lock); a branch lists its intended
# differences in ficus-tests/identity-expect.txt. Without that build each step uses its fixed reference (ID_REF, ...) and says so.
IDREF=; IDREF_NOTE=
if grep -Eq '^step (a3b-identity|t1a|dx0)[; ]' "$0"; then
  bash $R/ficus-tests/gatelock.sh run -x idref python3 $R/ficus-tests/idref.py ref --repo $R > $S/idref.out 2> $S/idref.err
  IDREF=$(grep '^/' $S/idref.out | tail -1); IDREF_NOTE=$(grep '^idref: ' $S/idref.err | tail -1); cat $S/idref.err; rm -f $S/idref.out $S/idref.err
fi
idnote() { if [ -n "$IDREF" ] && [ "$1" = "$IDREF" ]; then echo "$IDREF_NOTE"; else echo "idref: fixed reference $(basename "$1") used${IDREF_NOTE:+ ($IDREF_NOTE)}"; fi; }
step runtime;  mkdir -p $S/rt_tmp; (cd $R && TMPDIR=$S/rt_tmp sh runtime/test.sh 2>&1 | grep -vc "^ok" ; ) > $G/runtime.txt 2>&1; cat $G/runtime.txt     # expected: 0 non-ok lines
step attach;   python3 $R/ficus-tests/attach/attach.py --elm $B --rc > $G/attach.txt 2>&1; tail -1 $G/attach.txt     # expected: 405 cases, 0 differ (159 + 37 G70 + 56 G71 + 15 A3b + 18 A5a + 22 A5b + 15 A5f + 18 A5c + 23 A4b + 15 A4bf + 17 A4c + 4 JS-d1 + 2 JS-d2 + 3 JS-d3 + 1 JS-c1; JS-c1: 181 RUN js+c, 1 RUN c+js, 77 RUN c, those listed in jsc/attach_js.py; vector-js-ops and three package-*vector* cases run on JS)
step derive;   python3 $R/ficus-tests/derive/derive.py --elm $B -j 2 > $G/derive.txt 2>&1; tail -1 $G/derive.txt     # A4b: the derive matrix of A4a, with the rows A4b changed (expected: 57 cases, 0 differ; A4c: c-enum-use, c-tostring-use run)
step p1;       python3 $R/ficus-tests/p1/run.py --elm $B > $G/p1.txt 2>&1; tail -1 $G/p1.txt     # P1: extensible-record fields of custom types and derive over them (M2 lifted), Elm twins, --no-rc and --rc ASan+UBSan live 0 (expected: p1: 13 cases, 0 failed)
step ffi;      TMPDIR=$S python3 $R/ficus-tests/ffi/run.py --elm $B -j 4 > $G/ffi.txt 2>&1; tail -1 $G/ffi.txt     # FFI-a1 (docs/FFI-DESIGN.md D1-D4, D9, D12): pure externs in .fic modules, fixture shim, --no-rc and --rc ASan+UBSan live 0, refusals, JS refusal, .elm report equal to elm0193 (expected: ffi: 46 cases, 0 failed (32 FFI-a1 incl. review cases + 14 FFI-a2 man-*))
step io;       TMPDIR=$S python3 $R/ficus-tests/io/run.py --elm $B -j 4 > $G/io.txt 2>&1; tail -1 $G/io.txt     # IO-a (docs/IO-DESIGN.md IO-D1 to IO-D3, IO-D9): Cli.program, Cli.exit, Console on C (--no-rc, --rc ASan+UBSan live 0) and node: equal stdout, stderr, exit code and merged order; FizzBuzz .fic = the .elm worker under elm0193 and on C; closed pipe 141 on C and node; .elm import of Console = elm0193 (expected: io: 9 cases, 0 failed)
step listamb;  bash $R/ficus-tests/listamb/run.sh $B $(fresh la)/0.19.3 $S/la > $G/listamb.txt 2>&1 && sh $R/ficus-tests/listamb/elmid.sh $B $S/h_la/0.19.3 $S/laid >> $G/listamb.txt 2>&1; grep -E "^(listamb:|ok   elm-id|FAIL)" $G/listamb.txt     # listamb (E3 List.List fallback) and elm-mode: 8 cases against elm0193, e3plain (.elm) rejected as by elm0193, e3plainfic accepted; Cindiary/elm-id docs.json = elm0193 (expected: listamb: 8 cases, fail=0; ok elm-id)
step elmmode;  bash $R/ficus-tests/elmmode/run.sh $B $(fresh em)/0.19.3 $S/em > $G/elmmode.txt 2>&1; tail -1 $G/elmmode.txt     # fix/elm-mode: D10 case 2225 accepted in .elm (JS = elm0193) and BAD TYPE ARGUMENT in .fic (top, let, union); import Vector: MODULE NOT FOUND in .elm as elm0193 (JS and, fix/elm-strict, C), .fic compiles to C; a member in .elm: Elm's report plus the .fic hint; .elm importing a project .fic compiles; Confidenceman02/elm-select docs.json = elm0193 (expected: elmmode: 12 cases, fail=0)
step dx0;      idnote ${DX0_REF:-${IDREF:-$W/bin/elmficR1}}; BIN=$B REF=${DX0_REF:-${IDREF:-$W/bin/elmficR1}} bash $R/ficus-tests/dx0/run.sh > $G/dx0.txt 2>&1; tail -1 $G/dx0.txt     # DX0: ficus init / make --output=NAME / run / no C compiler, HTML and .c equal to elmficR1 (expected: dx0: 27 checks, 0 failed)
step wasm;     if [ -z "$WASI_SDK_PATH" ]; then echo "wasm: SKIP (WASI_SDK_PATH is not set)"; else ELM_HOME=$(fresh wa) bash $R/ficus-tests/runall/run.sh $B --wasm > $G/wasm.txt 2>&1; tail -1 $G/wasm.txt; fi     # W0 (docs/WASM-DESIGN.md section 7): every runall test built with make --target=wasm (wasi-sdk 34 of WASI_SDK_PATH), run under wasmtime with the default engine stack, stdout = golden, exit 0; SKIP without WASI_SDK_PATH (expected: wasm: 16 programs, 16 same, 0 known, all same or known)
step attach-wasm; if [ -z "$WASI_SDK_PATH" ]; then echo "attach-wasm: SKIP (WASI_SDK_PATH is not set)"; else python3 $R/ficus-tests/attach/attach_wasm.py --elm $B -j 4 > $G/attachwasm.txt 2>&1; tail -1 $G/attachwasm.txt; fi     # W1 (docs/WASM-DESIGN.md section 8): every attach RUN case with c in its kinds built with make --target=wasm (counted default) and run under wasmtime with the default engine stack, stdout = expected.out, exit 0; a stack trap is KNOWN only when listed in attach_wasm.py KNOWN (with the measured need), else it fails; SKIP without WASI_SDK_PATH
#   expected: attach-wasm: 258 programs, 258 same, 0 known, all same or known
step wasm-bench; if [ -z "$WASI_SDK_PATH" ]; then echo "wasm-bench: SKIP (WASI_SDK_PATH is not set)"; else ELM_HOME=$(fresh wb) python3 $R/ficus-tests/runall/bench.py --elm $B --baseline $W/results/wasm-bench/baseline.json > $G/wasmbench.txt 2>&1; grep -E "^(WORSE|median compute|wasm-bench:)" $G/wasmbench.txt; fi     # W0: report only, never fails: wasmtime against native clang and gcc, node against wasmtime, best of 3; WORSE lines for a ratio more than 15% above the baseline (written on the first run) (expected: wasm-bench: 13 programs; N ratios worse than the baseline by more than 15% (report only), or baseline written)
step sized-fuzz; python3 $R/ficus-tests/sized/fuzz.py --elm $B --seeds 40 --first 1000 -j 2 > $G/sizedfuzz.txt 2>&1; tail -1 $G/sizedfuzz.txt     # SIZED: 40 seeds of the 200 (expected: 40 seeds, 0 differ)
step stringdiff; TMPDIR=$S python3 $R/ficus-tests/stringdiff.py --elm $B --safe $SAFE --elm-home $(fresh sd) --seeds 6 --cases 300 --san > $G/stringdiff.txt 2>&1; tail -1 $G/stringdiff.txt
step types;    echo "tests/types $(git -C tests/types rev-parse --short HEAD)" > $G/types.txt; (cd tests/types && python3 typetests.py --elm $B --compare results/baseline.json >> $G/types.txt 2>&1); head -1 $G/types.txt; tail -4 $G/types.txt     # expected: 284 cases against the elm0193 baseline with the -fic twins (the PASS/FIXED/XFAIL split follows the tests/types commit on the step line; one case may flake under load: rerun)
step jsid;     $R/ficus-tests/jsid.sh $W/bin/elm0193 $B $S/jh $S/jw > $G/jsid.txt 2>&1; tail -2 $G/jsid.txt     # expected: JS identity 28
H=$(fresh ex); 
step jsc;      python3 $R/ficus-tests/jsc/run.py --elm $B -j 2 > $G/jsc.txt 2>&1; tail -1 $G/jsc.txt     # JS-a (docs/JS-FEATURES-DESIGN.md section 5): the same program to JavaScript and to C, stdout compared; sized members by name, 40 fuzz seeds, Float32 printing, edge values (expected: jsc: 150 cases, 149 same, 1 known, 0 differ, 0 js-refused, 0 c-refused; JS-b: 40 fuzz64-* seeds (Int64 within 2^53, Word64 full range, against C and the model), 5 jsb-* cases (Word64, literals, Int64/Bitwise64, C-then-JS build reuse, Word64 ports); JS-d1: 20 jsd1-* cases, rules 1 and 4; JS-d2: 20 jsd2-* cases, rules 2 and 3, max/min/clamp, literals, let-polymorphic uses; JS-d3: 19 jsd3-* cases, rule 5, let copies, eq, compare in containers)
step jsc-resolve; python3 $R/ficus-tests/jsc/resolve_check.py --elm $B -j 2 > $G/jscres.txt 2>&1; tail -1 $G/jscres.txt     # JS-d2 (risk 1 of docs/JS-FEATURES-DESIGN.md section 8): the member JsElab passes for each `a has m` equals the C specializer's (Ficus.ResolveTrace), jsd1/jsd2 cases and the attach RUN cases with constraints (expected: resolve_check: 145 programs (116 with JavaScript choices), 437 choices equal to C, 2 js-only, 76 dict, 0 differ; js-only is not an error)
step jsc-identity; sh $R/ficus-tests/jsc/identity.sh $B > $G/jscid.txt 2>&1; grep -E "^(JS identity|apps JS identity|jsc identity|DIFF)" $G/jscid.txt     # JS-a: Elm-only programs byte identical to elm0193 and elmficR1 (jsid fixtures and corpus apps, dev and --optimize) (expected: 28 identical x2, apps 7 identical x2, all identical)
step examples; (cd $R && python3 ficus-tests/examples.py --elm $B --safe $SAFE --elm-home $H > $G/ex1.txt 2>&1); grep -c "^ok" $G/ex1.txt; grep -E "FAIL" $G/ex1.txt | head     # expected: 298 ok (296 + runtime test_sched gcc and clang)
step ex-dropall; (cd $R && FIC_DROP_ALL=1 python3 ficus-tests/examples.py --elm $B --safe $SAFE --elm-home $H > $G/ex2.txt 2>&1); grep -c "^ok" $G/ex2.txt; grep -E "FAIL" $G/ex2.txt | head     # expected: 298 ok, as examples
step ex-rcsan; (cd $R && FICTEST_RC=1 FICTEST_SAN=1 python3 ficus-tests/examples.py --elm $B --safe $SAFE --elm-home $H > $G/ex3.txt 2>&1); grep -c "^ok" $G/ex3.txt; grep -E "FAIL" $G/ex3.txt | head     # expected: 298 ok, as examples (a lower count means FAIL lines)
step fbip;     python3 $R/ficus-tests/fbip_check.py --elm $B --elm-home $H --safe $SAFE > $G/fbip.txt 2>&1; tail -2 $G/fbip.txt     # expected: 0 failures
step effects-e2; python3 $R/ficus-tests/effects_e2.py --elm $B --elm-home $H > $G/effects2.txt 2>&1; tail -1 $G/effects2.txt     # E2 (docs/EFFECTS-CHECK.md steps 4 to 8): scheduler, timers, Random, ports, teardown against Elm 0.19.3 goldens (expected: effects_e2: all ok)
step effects-e3; python3 $R/ficus-tests/effects_e3.py --elm $B --elm-home $H > $G/effects3.txt 2>&1; tail -1 $G/effects3.txt     # E3a/E3b (docs/E3-PORTS-DESIGN.md): host value API, Array payloads, error texts, re-entrancy, flags against Elm 0.19.3 goldens (expected: effects_e3: all ok (E3a: 124 checks; E3af: 168, 42 cases))
step t1a;      idnote ${T1A_REF:-${IDREF:-$W/bin/elmficR0}}; python3 $R/ficus-tests/t1a/run.py --elm $B --ref ${T1A_REF:-${IDREF:-$W/bin/elmficR0}} --elm-home $H > $G/t1a.txt 2>&1; tail -1 $G/t1a.txt     # R1 gates: identity against elmficR0 (ficcus b79504a6, the base of R1 before the rename; names renamed in the reference text) unless T1A_REF. T1a-1 (docs/attach/T1A-NOTES.md): Concurrent on the E2 scheduler, 9 hand-reasoned cases --rc (O2, ASan+UBSan, DROP_ALL; live 0) and --no-rc, the JavaScript reference under node (C = JS), O6, seeded shuffle, C identity of effects3/e2review against A3B_REF (expected: t1a: all ok)
step e1review; python3 $R/ficus-tests/e1_review.py --elm $B --elm-home $H --targets > $G/e1review.txt 2>&1; tail -1 $G/e1review.txt     # E1 review (docs/E1-REVIEW.md): model ownership, R1..R5 with targets (expected: e1_review: all ok)
step effects-e1; python3 $R/ficus-tests/effects_e1.py --elm $B --elm-home $H > $G/effects1.txt 2>&1; tail -1 $G/effects1.txt     # E1 (and E1p switches): G17b, G17bFields, managers, SubsOrder (expected: effects_e1: all ok)
step e1p;      python3 $R/ficus-tests/e1p_measure.py --elm $B --elm-home $H --targets > $G/e1p.txt 2>&1; tail -1 $G/e1p.txt     # E1p (docs/E1P-DESIGN.md): the leaf split, H1..H7 and X programs at their targets (expected: e1p_measure: all ok)
step e1pr;     python3 $R/ficus-tests/e1p_review.py --elm $B --elm-home $H > $G/e1pr.txt 2>&1; tail -1 $G/e1pr.txt     # E1p review (docs/E1P-REVIEW.md): E1pR1, R10, R11, R13 gates; E1pR14LambdaSet a listed target (expected: e1p_review: all ok, 2 target rows)
step e1p-identity; python3 $R/ficus-tests/e1p_identity.py --elm $B --ref $W/bin/elmficG70a --elm-home $H --more > $G/e1pid.txt 2>&1; tail -1 $G/e1pid.txt     # E1p: C text changes only in split or dealiased functions, the 16 suite programs plus e1p, effects, effects2 (expected: e1p_identity: all ok)
step a3b-identity; idnote ${A3B_REF:-${IDREF:-$ID_REF}}; python3 $R/ficus-tests/a3b_identity.py --elm $B --ref ${A3B_REF:-${IDREF:-$ID_REF}} --elm-home $H --more > $G/a3bid.txt 2>&1; tail -1 $G/a3bid.txt     # A3b: C text of the suite and the e1p/effects programs byte identical to the reference (ID_REF, elmficR1; A3B_REF to change it), --rc and --no-rc (expected: 100 compiles compared, 0 differ (against ID_REF: elmficH1 since H1, elmficR1 since R1 gates, elmficA5c from A4b; E3a: 4 differ, E2Ports and E2PortsIn in both modes: programs with ports get runtime/fic_ports.h; e1p-identity reports the same two))
step e2review; python3 $R/ficus-tests/e2_review.py --elm $B --elm-home $H > $G/e2review.txt 2>&1; tail -1 $G/e2review.txt     # E2 review (docs/E2-REVIEW.md): every program is a gate (the targets became gates with the fixes)     # expected: all ok (the three example modes must agree)
step rcfaults; python3 $R/ficus-tests/rccheck_faults.py --elm $B --elm-home $H > $G/faults.txt 2>&1; tail -2 $G/faults.txt     # expected: 0 missed
step rcfaults-big; python3 $R/ficus-tests/rccheck_faults.py --elm $B --elm-home $H --only vec,fbip,reuse,evo,parse --sample 0.02 --seed 1 > $G/faults2.txt 2>&1; tail -2 $G/faults2.txt     # expected: 0 missed
step rcgate-san; python3 $R/ficus-tests/rc_gate.py --elm $B --elm-home $H --san > $G/rcgate.txt 2>&1; tail -3 $G/rcgate.txt
step suite;    python3 targets/run_all.py --san > $G/suite.txt 2>&1; tail -4 $G/suite.txt     # expected: PASS
step typed;    python3 $R/ficus-tests/typed_check.py --elm $B --safe $SAFE --elm-home $(fresh tc) --out $S/tcout --jobs 2 corpus/pkgs-sample corpus/apps > $G/typed.txt 2>&1; tail -3 $G/typed.txt     # expected: 568/12/1
step lib-rcsan; $R/ficus-tests/libsuite.sh rcsan $B $(fresh lib) $S/libw --compare results/baseline.json > $G/lib.txt 2>&1; tail -4 $G/lib.txt     # expected: no REGRESSION
step elmdiff;  python3 elmdiff/elmdiff.py --a ./bin/elm0193 --b $B --pkgs corpus/pkgs-sample --apps corpus/apps --out $S/elmdiff80 --elm-home $(fresh ed) --timeout 120 > $G/elmdiff.txt 2>&1; tail -4 $G/elmdiff.txt     # expected: 1160 SAME + 15 apps
# G53: the summary (the totals the steps above only show as the tail of their files)
step summary
# GATES-speed: a step that did not run in this run (a subset) has no result file: skipped, not a failure
[ ! -f $G/elmdiff.txt ] && echo "elmdiff: not run" || awk -F'|' '/^\| [A-Z_]+ \| [0-9]+ \|$/{ if ($2 == " SAME ") s+=$3; else d+=$3 } END{printf "elmdiff: %d SAME, %d DIFF (packages and apps)\n", s, d}' $G/elmdiff.txt
[ ! -f $G/suite.txt ] && echo "suite: not run" || awk '/^test /{t=1; next} t && NF==0{t=0} t{n++; if ($NF=="PASS") p++} END{printf "suite: %d PASS of %d programs, %d not PASS\n", p, n, n-p}' $G/suite.txt
echo "=== DONE $(date +%T)"
