#!/bin/bash
# E4 prime, withdrawn (CACHE-1, rev 383): Main.elm has primed names, which the compiler rejects, as Elm 0.19.3 does.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
FICUS_ELM=${FICUS_ELM:-$(ls -v "$root"/bin/elmfict* | tail -1)}
if "$root/tools/ficc-exe.sh" "$here/Main.elm" -o /tmp/e4-prime.exe >/dev/null 2>&1; then echo "e4-prime: accepted (FAIL)"; exit 1; fi
echo "e4-prime: rejected (ok)"
