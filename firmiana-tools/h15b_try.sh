#!/bin/sh
# usage: h15b_try.sh SRCDIR MODULE  (compile with --rc, build with stats, run once capped)
R=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || exit 1; W=$(dirname "$R")   # the workspace: the parent of the repository
S=${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/h15b}; mkdir -p "$S"   # S: the scratch directory (H = its Elm home)
D=$S/try_$2; rm -rf $D; mkdir -p $D; cp -r $1/elm.json $1/src $D/; cd $D
ELM_HOME=$S/H $R/firmiana-tools/safe $W/bin/elmficA16 make src/$2.fmn --output=x.c --rc >out.txt 2>&1 || { tail -30 out.txt; exit 1; }
gcc -std=c99 -O2 -ffp-contract=off -w -DFMN_STATS -I $R/targets/c x.c -o run -lm -lpthread && ( time ./run ) 2>&1
