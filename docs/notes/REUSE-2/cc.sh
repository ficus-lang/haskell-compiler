#!/bin/bash
# cc.sh file.c exe [extra flags]: the recipe of terminal/src/Native.hs
c=$1; exe=$2; shift 2
exec gcc -std=c99 -ffp-contract=off -O2 -mpopcnt "$@" "$c" -o "$exe" -lm
