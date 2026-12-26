#!/bin/sh
# T5-A6: walk.sh GBIN PRISTINE_ELM_HOME OUTDIR LABEL PROJECT ARGS...: ovfstack.py at -K$WK (default 256k) in a fresh copy of PROJECT.
B=$1; H=$2; O=$3; L=$4; D=$5; shift 5; S=$(cd "$(dirname "$0")" && pwd)/ovfstack.py
C=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-/tmp}/walk.XXXXXX"); mkdir "$C/p" "$C/h"; cp -r "$D/." "$C/p/"; rm -rf "$C/p/elm-stuff"; cp -r --reflink=auto "$H/0.19.3" "$C/h/"
(cd "$C/p" && ELM_HOME=$C/h GHCRTS="-K${WK:-256k} -M4g" timeout 300 systemd-run --user --scope --quiet -p MemoryMax=8G gdb -batch -x "$S" --args "$B" "$@" > "$O/$L.txt" 2>&1)
rm -rf "$C"
