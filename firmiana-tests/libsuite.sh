#!/bin/bash
# (R1) the old FICCUS_ELM/FICCUS_FLAGS are still set beside the new names. tools/ of the workspace is a link to firmiana-tools/ here.
# libsuite.sh MODE ELM ELM_HOME WORK [libtests.py arguments]
#
# Runs the library suite (tests/lib/libtests.py of the workspace, owned by the LIBRARY session) from a fresh scratch copy, so that
# nothing is written into tests/lib, and ALWAYS under the memory cap: the copy lives in WORK/root/tests/lib and WORK/root has links
# to the workspace's tools/ and bin/, which is where libtests.py looks for tools/safe (3 GB, timeout). The script refuses to run when
# tools/safe is not there.
#
#   MODE   norc | default | rcsan   (--no-rc oracle build; default flags; --rc with -DFMN_STATS under ASan+UBSan)
#   CASES=fmn  runs the cases of firmiana-tests/libcases (cases of the compiler session, same format) instead of tests/lib/cases
#   JOBS   parallel cases (default 1; only rcsan may use more, up to 4)
here=$(cd "$(dirname "$0")/../.." && pwd)
here_rep=$(cd "$(dirname "$0")/.." && pwd)
mode=$1; elm=$(realpath "$2"); home=$(realpath "$3"); work=$(realpath -m "$4"); shift 4
SP_REPO=$(dirname "$0")/..; . "$(dirname "$0")/safepath.sh"     # R1 gates: $FIRMIANA_SAFE, the repository's firmiana-tools/safe, else the workspace's tools/safe
[ -x "$SAFE" ] || { echo "libsuite.sh: no safe ($SAFE): not running without the memory cap" >&2; exit 2; }
jobs=${JOBS:-1}
case "$mode" in
  norc)    cmd="$here/tools/fmn-exe.sh {src} -o {out}"; export FIRMIANA_FLAGS=--no-rc FICCUS_FLAGS=--no-rc; jobs=1 ;;
  default) cmd="$here/tools/fmn-exe.sh {src} -o {out}"; unset FIRMIANA_FLAGS FICCUS_FLAGS; jobs=1 ;;
  rcsan)   cmd="$here/ficcus-haskell-compiler/firmiana-tests/fmn-exe-rc.sh {src} -o {out}"; export FIRMIANA_SAN=1 ;;
  *) echo "libsuite.sh: MODE is norc, default or rcsan" >&2; exit 2 ;;
esac
root="$work/root"
mkdir -p "$root/tests"
# tools/ of the copy: links to the workspace's tools/ entries, and safe = the one found above (libtests.py looks for ../../tools/safe)
[ -L "$root/tools" ] && rm "$root/tools"; mkdir -p "$root/tools"
for f in "$here"/tools/*; do [ -e "$f" ] && ln -sfn "$f" "$root/tools/$(basename "$f")"; done
ln -sfn "$SAFE" "$root/tools/safe"
[ -e "$root/bin" ] || ln -s "$here/bin" "$root/bin"
lib="$root/tests/lib-$mode-${CASES:-lib}"
mkdir -p "$lib"
cp -r "$here/tests/lib/." "$lib/"
# expectations that a decision of this repository changed since the cases were written (libexpect.json: case -> fields of case.json); in the copy only
python3 - "$lib/cases" "$here_rep/firmiana-tests/libexpect.json" <<'PY' || exit 2
import json, os, sys
for c, new in json.load(open(sys.argv[2], encoding="utf-8")).items():
    p = os.path.join(sys.argv[1], c, "case.json"); j = json.load(open(p, encoding="utf-8")); j.update(new)
    json.dump(j, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False)
PY
if [ "${CASES:-lib}" = fmn ]; then
  mv "$lib/cases" "$lib/cases-lib"; mkdir "$lib/cases"
  cp -r "$here/ficcus-haskell-compiler/firmiana-tests/libcases/." "$lib/cases/"
fi
cd "$lib" || exit 2
[ -x ../../tools/safe ] || { echo "libsuite.sh: the copy does not see tools/safe" >&2; exit 2; }
ELM_HOME="$home" FIRMIANA_ELM="$elm" FICCUS_ELM="$elm" exec python3 libtests.py --elm-home "$home" --jobs "$jobs" --timeout 120 --ficcus-cmd "$cmd" "$@"
