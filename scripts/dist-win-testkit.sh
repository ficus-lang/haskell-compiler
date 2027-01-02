#!/bin/bash
# RELEASE-2: the test kit WIN-KIT2 for a finished Windows kit, with that kit's own fmn.exe, and its trial under Wine. The result
# is the second file of the draft release that .github/workflows/windows.yml reads.
# usage: REF=LINUX_FMN scripts/dist-win-testkit.sh KIT.zip [OUT_DIR]      (default: the folder of KIT.zip)
# REF: a Linux fmn of the same compiler sources (it gives the expected texts). S: scratch. Heavy: run it under the gate lock.
# windkit2.py and windkit2.c are test sources of the branch test/win-kit2, which is not merged: they are copied out of that
# commit for the run and removed again.
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
fail() { echo "dist-win-testkit.sh: $*" >&2; exit 1; }
[ $# -ge 1 ] && [ -f "$1" ] || fail "usage: REF=LINUX_FMN scripts/dist-win-testkit.sh KIT.zip [OUT_DIR]"
KIT=$(realpath "$1"); OUT=$(realpath -m "${2:-$(dirname "$KIT")}")
[ -n "${REF:-}" ] || fail "give REF (a Linux fmn of the same compiler sources)"
REF=$(realpath "$REF")
export PYTHONDONTWRITEBYTECODE=1
VERSION=$(sed -n 's/^firmianaVersion = "\(.*\)"$/\1/p' compiler/src/Firmiana/Dist.hs)
KITCOMMIT=bcb617f73
WORKSPACE=$(dirname "$R")
S=$(mktemp -d "${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}}/testkit.XXXXXX")
T=firmiana-tests/t5
[ ! -e "$T/windkit2.py" ] && [ ! -e "$T/windkit2.c" ] || fail "$T/windkit2.py or .c is there already"
cleanup() {
  WINEPREFIX="$S/wine copy/wine" wineserver -k 2>/dev/null || true
  rm -f "$T/windkit2.py" "$T/windkit2.c"; rm -rf "$S"
}
trap cleanup EXIT
git cat-file -e "$KITCOMMIT:$T/windkit2.py" 2>/dev/null || fail "no commit $KITCOMMIT here (branch test/win-kit2)"
git show "$KITCOMMIT:$T/windkit2.py" > "$T/windkit2.py"
git show "$KITCOMMIT:$T/windkit2.c" > "$T/windkit2.c"
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$KIT" "$S/download"
EXE=$S/download/firmiana-$VERSION-windows-x86_64/bin/fmn.exe
[ -f "$EXE" ] || fail "no firmiana-$VERSION-windows-x86_64/bin/fmn.exe in $KIT"
COMMIT=$(git rev-parse --short=9 HEAD)
# the Wine folder's name has a space: the kit is tried from a copy below it
timeout 5400 python3 "$T/windkit2.py" --exe "$EXE" --ref "$REF" --commit "$COMMIT" --out "$S/out" --wine "$S/wine copy" \
  --winhost "${WINHOST:-$WORKSPACE/tools/win-host/llvm-mingw-20261202-ucrt-x86_64}" \
  --mingw "${MINGW:-$WORKSPACE/tools/llvm-mingw-20261202}/bin/x86_64-w64-mingw32-clang" \
  --vsix "${VSIX:-$WORKSPACE/vscode-firmiana/firmiana-0.5.0.vsix}"
mkdir -p "$OUT"
cp "$S/out/firmiana-win-kit-WIN-KIT2-$COMMIT.zip" "$OUT/firmiana-win-test-kit-$VERSION.zip"
# the verdict on the trial under Wine (no PowerShell there)
python3 - "$S/wine copy/try/firmiana-win-kit-WIN-KIT2-$COMMIT" <<'PY'
import os, sys
sys.path.insert(0, ".github/win")
import wintest
text = "".join(open(os.path.join(sys.argv[1], n), errors="replace").read() for n in ("results.txt", os.path.join("fix1", "results.txt")))
bad = wintest.judge(text, wine=True)
for line in bad: print("dist-win-testkit.sh: " + line)
print("dist-win-testkit.sh: WIN-KIT2 under Wine: %s" % ("FAIL, %d findings" % len(bad) if bad else "ok"))
sys.exit(1 if bad else 0)
PY
echo "$OUT/firmiana-win-test-kit-$VERSION.zip"
