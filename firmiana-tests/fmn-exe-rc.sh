#!/bin/bash
# fmn-exe-rc.sh SRC.fmn -o EXE : like tools/fmn-exe.sh, but the program is compiled with `--rc` and built with -DFMN_STATS, so that
# it ends with a nonzero exit status when objects are still live; with FIRMIANA_SAN=1 also with AddressSanitizer + UBSan (malloc, no
# pool, leaks reported). For tests/lib/libtests.py --ficcus-cmd "firmiana-tests/fmn-exe-rc.sh {src} -o {out}".
here=$(cd "$(dirname "$0")/../.." && pwd)
src=$(realpath "$1"); out=$(realpath -m "$3")
elm=${FIRMIANA_ELM:-$(ls -v "$here"/bin/elmfic* | tail -1)}
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/src"
cp "$src" "$w/src/Main.fmn"
cat > "$w/elm.json" <<'JSON'
{
  "type": "application",
  "source-directories": ["src"],
  "elm-version": "0.19.3",
  "dependencies": {
    "direct": {"elm/core": "1.0.5", "elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/bytes": "1.0.8", "elm/regex": "1.0.0", "elm/random": "1.0.0"},
    "indirect": {"elm/time": "1.0.0"}
  },
  "test-dependencies": {"direct": {}, "indirect": {}}
}
JSON
(cd "$w" && "$elm" make src/Main.fmn --output="$out.c" --rc) || exit 1
cc=${FIRMIANA_CC:-gcc}
san=""
if [ -n "$FIRMIANA_SAN" ]; then
  san="-fsanitize=address,undefined -fno-sanitize-recover=undefined -g -DFMN_NO_POOL"
  if [ "$cc" = clang ]; then san="$san -fuse-ld=bfd"; fi
fi
$cc -std=c99 -O1 -ffp-contract=off -w -DFMN_STATS $san -I "$(cd -P "$(dirname "$0")" && pwd -P)/../targets/c" "$out.c" -o "$out" -lm
