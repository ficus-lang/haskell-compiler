#!/bin/bash
# roc-build.sh MODE OUTDIR NAME=DIR...    build the Roc program DIR/main.roc as OUTDIR/NAME-MODE, for every NAME=DIR
#   roc          Roc 0.1.0, --target=x64v1musl (static musl, the baseline x86-64 level; Roc cannot target x86-64-v2)
#   roc-native   Roc 0.1.0, the default target (the CPU of this machine, static musl)
#   roc-nightly  the nightly of 28 December 2026, --target=x64v1musl
# All with --opt=speed and --no-cache.  ROC=... and ROC_NIGHTLY=... override the compilers.
# The platform copy with an x64v1musl entry is the one of bench/roc-primes/build.sh (FiccusDevel): basic-cli 0.29.0 lists
# only x64musl, which compiles for the native CPU, so the cached platform is copied to a scratch directory, given the
# entry and passed with --replace-dep.  Nothing in RocStuff or in the cached packages changes.
# A program that does not build gets one line "roc-build: NAME-MODE failed" and the log OUTDIR/NAME-MODE.log.
# Exit code 3: there is no Roc compiler for MODE.
set -eu
[ $# -ge 3 ] || { sed -n 2,4p "$0" >&2; exit 2; }
mode=$1; mkdir -p "$2"; out=$(cd "$2" && pwd); shift 2
stuff=$HOME/Documents/RocStuff
url=https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst
case $mode in
  roc|roc-native) roc=${ROC:-$stuff/roc-linux_x86_64-0.1.0/roc} ;;
  roc-nightly) roc=${ROC_NIGHTLY:-$stuff/roc_nightly-linux_x86_64-2026-12-28-23ebd0a/roc} ;;
  *) echo "roc-build: unknown mode $mode" >&2; exit 2 ;;
esac
[ -x "$roc" ] || { echo "roc-build: no Roc compiler at $roc, $mode skipped"; exit 3; }
cap=(systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 1800)
tgt=()
if [ "$mode" != roc-native ]; then
  pk=$HOME/.cache/roc/packages/$(basename "$url" .tar.zst)
  [ -d "$pk/targets" ] || { echo "roc-build: basic-cli 0.29.0 is not in $pk, $mode skipped"; exit 3; }
  plat=$(mktemp -d "${TMPDIR:-/tmp}/rocplat.XXXXXX"); trap 'rm -rf "$plat"' EXIT
  cp -r "$pk/." "$plat/"; rm -f "$plat"/*.tar.zst
  cp -r "$plat/targets/x64musl" "$plat/targets/x64v1musl"
  sed -i 's|^\(\s*\)x64musl: \(.*\)$|&\n\1x64v1musl: \2|' "$plat/main.roc"
  grep -q x64v1musl "$plat/main.roc" || { echo "roc-build: platform patch failed" >&2; exit 1; }
  tgt=(--target=x64v1musl --replace-dep "$url" "$plat/main.roc")
fi
bad=0
for pair in "$@"; do
  name=${pair%%=*}; dir=${pair#*=}; log=$out/$name-$mode.log
  rm -f "$out/$name-$mode"
  (cd "$dir" && "${cap[@]}" "$roc" build --opt=speed ${tgt[@]+"${tgt[@]}"} --no-cache --output="$out/$name-$mode" main.roc) >"$log" 2>&1 || true
  # roc exits with a non-zero code for warnings too: the binary decides
  [ -x "$out/$name-$mode" ] || { echo "roc-build: $name-$mode failed, see $log"; bad=1; }
done
exit $bad
