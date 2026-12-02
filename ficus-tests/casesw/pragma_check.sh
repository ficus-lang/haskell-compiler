#!/bin/sh
# CASE-sw B2: does #pragma GCC optimize ("no-jump-tables") keep the command-line options? usage: pragma_check.sh FILE.c-with-pragma RT_DIR
# (1) no vfmadd in a*b+c with -ffp-contract=off -mfma (and one with =fast: the control), (2) fic_main after the pragma equals the
# same file built without the pragma and with -fno-jump-tables (labels normalised), (3) -Wall -Wextra warnings still appear.
set -e; T=$(mktemp -d); F=$1; RT=$2; cp "$F" $T/a.c; grep -v "pragma GCC optimize" $T/a.c > $T/b.c
for f in a b; do printf '%s\n' '__attribute__((noinline)) double probe_fma(double a, double b, double c) { return a * b + c; }' 'int probe_warn(int n, unsigned u) { int unused_local; if (n < u) return 1; return 0; }' >> $T/$f.c; done
G="gcc -I $RT -std=c99 -O2 -mfma"; fma() { awk '/^probe_fma:/,/\.size\tprobe_fma/' $1 | grep -c vfmadd || true; }
$G -ffp-contract=off -S $T/a.c -o $T/a1.s; $G -ffp-contract=fast -S $T/a.c -o $T/a2.s; $G -ffp-contract=off -fno-jump-tables -S $T/b.c -o $T/b3.s
echo "(1) vfmadd: pragma + off = $(fma $T/a1.s) (want 0); pragma + fast = $(fma $T/a2.s) (control, want 1)"
norm() { awk '$0=="fic_main:"{p=1} p{print} p&&/\.size\t/{exit}' $1 | sed -E 's/\.L[A-Z]*[0-9]+/.L/g' | grep -v '^\s*\.cfi\|^\s*\.loc'; }
echo "(2) fic_main differs from the -fno-jump-tables build in $(diff $(norm $T/a1.s > $T/n1; echo $T/n1) $(norm $T/b3.s > $T/n2; echo $T/n2) | wc -l) lines (want 0)"
$G -ffp-contract=off -Wall -Wextra -c $T/a.c -o /dev/null 2> $T/w || true
echo "(3) probe warnings: $(grep -c 'sign-compare\|unused variable' $T/w) (want 2)"; rm -r "$T"
