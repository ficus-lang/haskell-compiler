# CLO-RET trial (docs/notes/CLO-RET.md)

Hand edits of the C that `bin/elmficINTEG27b` (c7768bc0) generates; they rely on its generated names and text.

- `edit_cm.py typed|fallback IN.c OUT.c`: `bench/notes/repro/closure-maybe` (workspace root).
- `edit_calc.py IN.c OUT.c [--no-typed] [--inline]`: calc-adapted built with `ParseLoopCase.fic` in place of
  `bench/morphic/common/src/ParseLoop.fic` (`map`, `andThen`, `skipPre`, `skipPost` written with `case`).
- `measure.sh OUTDIR LABEL EXE [ARGS]`: lowest of 3 pinned runs, `cycles:u`, `instructions:u`, text size, md5 of stdout.

C from `make src/Main.fic --optimize --output=X.c`; built with `-std=c99 -ffp-contract=off -O2 -mpopcnt` (TinyC:
`-std=c99`; WASM: the flags of terminal/src/Wasm.hs). Input of calc: `200`, then `calc_exprs.txt`, then a newline.
Checks: stdout against `bench/morphic/calc-adapted/expected.txt`; `-DFIC_STATS` (live 0); `-DFIC_UNBOX_CHECK`;
`-fsanitize=address,undefined -DFIC_NO_POOL`.
