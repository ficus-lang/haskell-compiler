#!/bin/bash
# build.sh WORK UNMAPPED -- the compiler with HeldPlugin, as WORK/elmficHELD. WORK/held-dist holds the plugin (built here when missing);
# UNMAPPED is a t5-unmapped.tsv: its R20 definitions (knots that stay lazy in Ficus too) are left alone. Run it inside the gate lock and a
# memory limit (about 10 GB).
set -e
W=$(realpath "$1"); U=$(realpath "$2"); cd "$(dirname "$0")"; R=$(realpath ../../..)
[ -d "$W/held-dist/packagedb" ] || cabal build -j1 --offline --builddir="$W/held-dist" held-plugin
DB=$(ls -d "$W"/held-dist/packagedb/ghc-*)
skip=""; for n in $(awk -F'\t' '$5=="R20"{print $2"."$4}' "$U" | sort -u); do skip="$skip -fplugin-opt=HeldPlugin:$n"; done
# a copy of the sources in WORK/held-tree, with one splice empty: Develop.StaticFiles runs the compiler inside GHC, on the pages of
# `ficus reactor`, and a place that does not end would end the build instead of the program that shows it
T=$W/held-tree; mkdir -p "$T"
(cd "$R"; git ls-files -z | grep -zv "^ficus-tests/\|^docs/" | rsync -a --from0 --files-from=- ./ "$T"/)
sed -i 's/\$(TH.buildReactorFrontEnd)/mempty/; s/^import qualified Develop.StaticFiles_TH as TH$//' "$T/terminal/src/Develop/StaticFiles.hs"
cd "$T"; rm -f cabal.project.local
printf 'packages: ./*.cabal\npackage elm\n  flags: +persistent-types +sequential\n' > cabal.project
P="--offline --builddir=dist-newstyle/held"
cabal -j1 $P build exe:ficus --ghc-options="-package-db $DB -plugin-package held-plugin -package held-plugin -fplugin=HeldPlugin $skip +RTS -M6g -RTS"
cp "$(cabal $P list-bin exe:ficus)" "$W/elmficHELD"
