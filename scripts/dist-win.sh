#!/bin/bash
# RELEASE-2: builds firmiana-<version>-windows-x86_64.zip: bin/fmn.exe (the compiler written in Firmiana, cross-built on Linux
# as for the Windows test kit: firmiana-tests/t5/e1build.py and winbuild.py), docs/, LICENSE, README.md (README-WINDOWS.md),
# THIRD-PARTY-NOTICES (win-notices.pl), share/firmiana/include/fmn_ffi.h and the Windows files of the GUI host.
# usage: GUI_HOST_DIR=DIR REF=LINUX_FMN scripts/dist-win.sh [OUT_DIR]      (default: ./dist-out)
# REF: a Linux fmn of the same compiler sources; it translates the compiler to C. FMN_EXE=path packs that fmn.exe instead of
# building one. MINGW: llvm-mingw 20261202 for Linux (default ../tools/llvm-mingw-20261202). S: scratch for the build.
# The build is heavy (GHC -j1, then a self-host): run it under the gate lock,
#   bash firmiana-tests/gatelock.sh run -x dist-win bash scripts/dist-win.sh
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
OUT=$(realpath -m "${1:-$R/dist-out}")
export PYTHONDONTWRITEBYTECODE=1
fail() { echo "dist-win.sh: $*" >&2; exit 1; }
VERSION=$(sed -n 's/^firmianaVersion = "\(.*\)"$/\1/p' compiler/src/Firmiana/Dist.hs)
[ -n "$VERSION" ] || fail "cannot read the version from compiler/src/Firmiana/Dist.hs"
GUI=${GUI_HOST_DIR:-}
[ -n "$GUI" ] || fail "give GUI_HOST_DIR (the release build of the desktop host)"
[ -f "$GUI/docs/DESKTOP-APPS.md" ] || fail "no docs/DESKTOP-APPS.md in $GUI"
[ -f "$GUI/dist/gui-host-services.txt" ] || fail "no dist/gui-host-services.txt in $GUI"
MINGW=$(realpath -m "${MINGW:-$R/../tools/llvm-mingw-20261202}")
[ -x "$MINGW/bin/x86_64-w64-mingw32-clang" ] || fail "no llvm-mingw in $MINGW"
THREADS=$MINGW/x86_64-w64-mingw32/share/mingw32/COPYING.winpthreads.txt
[ -f "$THREADS" ] || THREADS=${THREADS_NOTICE:-$R/../tools/win-host/llvm-mingw-20261202-ucrt-x86_64/x86_64-w64-mingw32/share/mingw32/COPYING.winpthreads.txt}
[ -f "$THREADS" ] || fail "no COPYING.winpthreads.txt (give THREADS_NOTICE)"
S=$(mktemp -d "${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}}/dist-win.XXXXXX"); trap 'rm -rf "$S"' EXIT

if [ -n "${FMN_EXE:-}" ]; then
  EXE=$(realpath "$FMN_EXE")
else
  [ -n "${REF:-}" ] || fail "give REF (a Linux fmn of the same compiler sources), or FMN_EXE"
  REF=$(realpath "$REF")
  [ -z "$(git status --porcelain --untracked-files=no)" ] || fail "uncommitted changes: fmn.exe would not be the commit it names"
  # the commit and date that fmn.exe names: this checkout's, as the Linux kit (dist-static.sh) does
  export FIRMIANA_BUILD_COMMIT=${FIRMIANA_BUILD_COMMIT:-$(git rev-parse --short=8 HEAD)}
  export FIRMIANA_BUILD_DATE=${FIRMIANA_BUILD_DATE:-$(git log -1 --format=%cs)}
  echo "dist-win: HIE files and t5 (GHC -j1) $(date +%T)"
  python3 - "$S" <<'PY'
import sys, types
sys.path.insert(0, "firmiana-tests/t5")
import fixedpoint_gate
hie, t5 = fixedpoint_gate.build(types.SimpleNamespace(hie=None, t5=None), sys.argv[1])
if not hie: sys.exit(1)
open(sys.argv[1] + "/tools", "w").write("%s\n%s\n" % (hie, t5))
PY
  HIE=$(sed -n 1p "$S/tools"); T5=$(sed -n 2p "$S/tools")
  echo "dist-win: translation $(date +%T)"
  python3 firmiana-tests/t5/e1build.py --compiler "$REF" --t5 "$T5" --hie "$HIE" --work "$S/stage1" --to translate
  python3 -c 'import sys; sys.path.insert(0, "firmiana-tests/t5"); import e1build, kernels; kernels.home(sys.argv[1])' "$S/stage1"
  echo "dist-win: fmn.exe $(date +%T)"
  python3 firmiana-tests/t5/winbuild.py --compiler "$REF" --work "$S/stage1" --mingw "$MINGW/bin/x86_64-w64-mingw32-clang" --level=-O1
  EXE=$S/stage1/windows/fmn.exe
fi
[ "$(head -c2 "$EXE")" = MZ ] || fail "$EXE is not a Windows program"

NAME=firmiana-$VERSION-windows-x86_64
K=$S/stage/$NAME
mkdir -p "$K/bin" "$K/docs/guide" "$K/share/firmiana/include"
cp "$EXE" "$K/bin/fmn.exe"
"$MINGW/bin/x86_64-w64-mingw32-strip" "$K/bin/fmn.exe"
for f in docs/guide/0[0-8]-*.md; do sed '/^<!-- guide/d' "$f" > "$K/docs/guide/$(basename "$f")"; done
cp docs/KNOWN-ISSUES.md "$GUI/docs/DESKTOP-APPS.md" "$K/docs/"
[ ! -d "$GUI/examples" ] || scripts/dist-examples.sh "$GUI/examples" "$K/docs/examples"
cp LICENSE "$K/LICENSE"
# the SHA-256 that GitHub's release page of llvm-mingw 20261202 gives; the workflow checks the same
LLVM_MINGW_SHA256=$(sed -n 's/^ *LLVM_MINGW_SHA256: *//p' .github/workflows/windows.yml)
[ ${#LLVM_MINGW_SHA256} = 64 ] || fail "cannot read LLVM_MINGW_SHA256 from .github/workflows/windows.yml"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@LLVM_MINGW_SHA256@/$LLVM_MINGW_SHA256/g" scripts/README-WINDOWS.md > "$K/README.md"
install -m644 runtime/fmn_ffi.h "$K/share/firmiana/include/"
# dist-gui-win.sh appends to THIRD-PARTY-NOTICES when it is there: it is written afterwards, by win-notices.pl, which has that part
GUI_HOST_DIR=$GUI scripts/dist-gui-win.sh "$GUI" "$K"
install -m644 "$GUI/dist/gui-host-services.txt" "$K/share/firmiana/gui-host-services.txt"
perl scripts/win-notices.pl scripts/THIRD-PARTY-NOTICES scripts/THIRD-PARTY-NOTICES-WINDOWS "$THREADS" | sed "s/@VERSION@/$VERSION/g" > "$K/THIRD-PARTY-NOTICES"

mkdir -p "$OUT"
rm -f "$OUT/$NAME.zip"
# the same bytes from the same files: sorted names, the commit's time
python3 - "$S/stage" "$OUT/$NAME.zip" "$(git log -1 --format=%ct)" <<'PY'
import os, sys, time, zipfile
root, out, when = sys.argv[1], sys.argv[2], time.gmtime(int(sys.argv[3]))[:6]
with zipfile.ZipFile(out, "w") as z:
    for where, dirs, names in os.walk(root):
        dirs.sort()
        for n in sorted(names):
            path = os.path.join(where, n)
            info = zipfile.ZipInfo(os.path.relpath(path, root).replace(os.sep, "/"), when)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = (0o755 if n.endswith(".exe") else 0o644) << 16
            z.writestr(info, open(path, "rb").read(), compresslevel=9)
PY
python3 scripts/kitcheck.py "$OUT/$NAME.zip" >&2
echo "$OUT/$NAME.zip"
