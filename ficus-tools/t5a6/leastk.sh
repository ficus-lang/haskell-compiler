#!/bin/sh
# T5-A6: leastk.sh BIN PRISTINE_ELM_HOME DIR ARGS... (a fresh ELM_HOME copy per attempt, so dependencies are built again): the least -K (powers of two from 256k) at which `BIN ARGS` in a fresh copy of DIR does not overflow.
B=$1; H=$2; D=$3; shift 3; C=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-/tmp}/leastk.XXXXXX"); cp -r "$D/." "$C/"
for k in 256 512 1024 2048 4096 8192 16384 65536; do
  rm -rf "$C/elm-stuff" "$C.home"; mkdir "$C.home"; cp -r --reflink=auto "$H/0.19.3" "$C.home/"; o=$(cd "$C" && ELM_HOME=$C.home GHCRTS="-K${k}k" timeout 300 "$B" "$@" 2>&1); rc=$?
  case $o in *"stack overflow"*|*"Stack space overflow"*) ;; *) echo "${k}k rc=$rc"; break;; esac
done
rm -rf "$C" "$C.home"
