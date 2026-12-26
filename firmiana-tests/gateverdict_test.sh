#!/bin/bash
# GATES-speed part 5: tests of firmiana-tests/gateverdict.py on a small gates file run like gates.sh (gatelock.sh sourced, so the
# exit status trap is on; GATES_NOLOCK=1: no locks). No compiler needed.  bash firmiana-tests/gateverdict_test.sh
R=$(cd "$(dirname "$0")/.." && pwd); PATH=$(echo "$PATH" | tr : '\n' | grep -v wasi | paste -sd:)     # native clang first (attach.py checks it before its arguments)
T=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/gvtest.XXXXXX"); trap 'rm -rf "$T"' EXIT
FAILRE='Traceback|REGRESSION|(^|[^X])FAIL|No such file|cannot open|command not found|(^|[^0-9.])[1-9][0-9]* (differ|failed|failures|missed|DIFF|not PASS)'
cat > $T/ok.py <<'EOF'
import sys; print("10 cases, 0 differ from expected.tsv (3 cached)"); print({'PASS': 7, 'XFAIL': 1}); sys.exit(0)
EOF
cat > $T/exit1.py <<'EOF'
import sys; print("10 cases, 0 differ"); sys.exit(1)
EOF
cat > $T/gates.sh <<EOF
#!/bin/bash
G=$T/g; mkdir -p \$G; R=$R
GATES_NOLOCK=1; . \$R/firmiana-tests/gatelock.sh
step() { gl_step "\$1"; echo "=== \$1 \$(date +%T)"; }
step good;     python3 $T/ok.py > \$G/a.txt 2>&1; head -1 \$G/a.txt     # expected: 10 cases, 0 differ
step dictsum;  python3 $T/ok.py > \$G/b.txt 2>&1; tail -1 \$G/b.txt     # expected: 8 cases against the baseline
step badarg;   python3 \$R/firmiana-tests/attach/attach.py --no-such-argument > \$G/c.txt 2>&1; tail -1 \$G/c.txt     # expected: 10 cases, 0 differ
step badarg2;  python3 \$R/firmiana-tests/rccheck_faults.py --elm x > \$G/d.txt 2>&1; tail -1 \$G/d.txt
step count;    python3 $T/ok.py > \$G/e.txt 2>&1; cat \$G/e.txt     # expected: 11 cases, 0 differ
step noline;   python3 $T/ok.py > \$G/f.txt 2>&1     # expected: 10 cases, 0 differ
step exit1;    python3 $T/exit1.py > \$G/g.txt 2>&1; tail -1 \$G/g.txt     # expected: 10 cases, 0 differ
step exempt;   python3 $T/exit1.py > \$G/h.txt 2>&1; tail -1 \$G/h.txt     # expected: 10 cases, 0 differ
step subsh;    (cd $T && python3 $T/exit1.py > \$G/i.txt 2>&1); tail -1 \$G/i.txt     # expected: 10 cases, 0 differ
step plain;    echo "nothing to compare"
echo "=== DONE \$(date +%T)"
EOF
printf '%s\n' "exempt --- exit status 1 (exit1.py)" > $T/expected.txt
bash $T/gates.sh > $T/log 2>&1
python3 $R/firmiana-tests/gateverdict.py --log $T/log --steps "good dictsum badarg badarg2 count noline exit1 exempt subsh plain" --gates $T/gates.sh \
  --expected $T/expected.txt --failre "$FAILRE" > $T/v
want="good pass
dictsum pass
badarg fail
badarg2 fail
count fail
noline fail
exit1 fail
exempt pass
subsh fail
plain pass"
got=$(awk '{print $1, $2}' $T/v)
if [ "$got" = "$want" ]; then echo "gateverdict_test: 10 checks, 0 failed"; else
  echo "gateverdict_test: FAIL"; diff <(echo "$want") <(echo "$got"); cat $T/v; echo "--- log"; cat $T/log; exit 1; fi
