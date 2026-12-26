#!/bin/sh
# T5-A6: mkwrap.sh K REAL LOGROOT: writes REAL-kK, a BIN for nq that runs REAL with GHCRTS=-KK (only the compiler sees it,
# not elm0193) and keeps each run's cwd, arguments and stderr in LOGROOT/K/ (exec keeps the pid, so kills work).
set -eu
K=$1; REAL=$2; D=$3/$K; mkdir -p "$D"
cat > "$REAL-k$K" <<W
#!/usr/bin/bash
f=$D/\$\$.\$RANDOM\$RANDOM
{ printf '%s\n%s\n' "\$PWD" "\$*" > "\$f"; } 2>/dev/null || exec env GHCRTS=-K$K "$REAL" "\$@"
GHCRTS=-K$K exec "$REAL" "\$@" 2> >(exec /usr/bin/tee -a "\$f" >&2)
W
chmod +x "$REAL-k$K"; echo "$REAL-k$K"
