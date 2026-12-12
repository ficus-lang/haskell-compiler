# t5: the translator from the compiler's Haskell sources to Ficus

Design: `docs/T5-TRANSLATOR-DESIGN.md`. State and results: `docs/T5-SKEL-NOTES.md`. Only packages of the global GHC 9.10.3 package
database are used. Run everything from the root of the compiler.

1. HIE files. `cabal.project.local` (not committed):

       package elm
         ghc-options: -O0 -fwrite-ide-info -hiedir=<root>/dist-newstyle/t5-hie +RTS -M6g -RTS

   then `sh ficus-tests/stamp.sh; cabal -j1 --offline build exe:ficus` (about 2 minutes). Remove the file afterwards: it also turns
   optimization off.
2. `cd ficus-tools/t5; cabal build -j1 --offline exe:t5`
3. `t5 survey --hie DIR --out DIR`: construct counts per module, group and in total, call graph and tail call SCCs, `do` block monads,
   library names.
4. `t5 translate --hie DIR --out DIR [--subset --lib ficus-tools/t5/lib] MODULE...|all`: the Ficus modules and `t5-report.txt`. Exit
   code 2 when something is UNMAPPED (no rule) or PENDING (rule not implemented yet); both fail to compile on purpose.
   `--subset` leaves such declarations out, and everything that needs them, so that the rest can be compiled.
5. `t5 preview --hie DIR --out DIR`: what is not mapped, over all modules except the hand written kernel modules.
6. `python3 ficus-tools/t5/check/check.py <compiler>`: the pilot modules and the rules fixture against Haskell.
   `python3 ficus-tools/t5/check/port_diff.py <port>/src <out> MODULE...`: against the user's Elm in Elm port.

`survey/` has the tables of steps 3 and 5 for `62395076`. `t5-names.tsv` is the name table; a library name that is not in it is never guessed. `lib/` has the hand written Ficus helpers it
refers to.
