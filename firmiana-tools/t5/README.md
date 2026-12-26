# t5: the translator from the compiler's Haskell sources to Firmiana

Design: `docs/T5-TRANSLATOR-DESIGN.md`. State and results: `docs/T5-SKEL-NOTES.md`. Only packages of the global GHC 9.10.3 package
database are used. Run everything from the root of the compiler.

1. HIE files. `cabal.project.local` (not committed):

       package elm
         flags: +persistent-types +sequential
         ghc-options: -O0 -fwrite-ide-info -hiedir=<root>/dist-newstyle/t5-hie +RTS -M6g -RTS

   then `sh firmiana-tests/stamp.sh; cabal -j1 --offline build exe:fmn` (about 2 minutes). The flags make the names of `Type.Store` resolve to
   the store that the port uses, and take `ThreadSafe.*` without threads (`src/sequential`). After a change of the compiler build it again: t5 refuses a HIE file of another version of its source. Remove the file afterwards: it also turns optimization off.
2. `cd firmiana-tools/t5; cabal build -j1 --offline exe:t5`
3. `t5 survey --hie DIR --out DIR`: construct counts per module, group and in total, call graph and tail call SCCs, `do` block monads,
   library names.
4. `t5 translate --hie DIR --out DIR [--subset --lib firmiana-tools/t5/lib] MODULE...|all`: the Firmiana modules and `t5-report.txt`. Exit
   code 2 when something is UNMAPPED (no rule) or PENDING (rule not implemented yet); both fail to compile on purpose.
   `--subset` leaves such declarations out, and everything that needs them, so that the rest can be compiled.
   `--assume` (with `--subset`) gives what is not mapped a type and no body instead, which type checks every fully mapped declaration.
5. `t5 preview --hie DIR --out DIR`: what is not mapped, over all modules except the hand written kernel modules; `t5-mapped.tsv` lists
   the fully mapped declarations, `t5-unmapped.tsv` says for each gap whether `make` to C needs it (`causes.py BEFORE AFTER`: by cause), and `t5-lazy.tsv` what Haskell computes
   only on some paths, with what R28 (`T5.Delay`) makes of it. `t5-held.tsv`: what a constructor, a list, a tuple or an unknown function gets and that could fail or recurse (Firmiana computes it, Haskell may not); `held/` is the test for it. `t5-cells.tsv`: top level values that would read a cell at the start of the program (none is right). `later` in `t5-unmapped.tsv`: a kernel
   that refuses for now (GLSL).
6. `python3 firmiana-tools/t5/check/check.py <compiler>` (a compiler that knows the cells of `Kernel.IORef`, so T5-rules5 or later; it knows them only with `FIRMIANA_SELFHOST=1`, which `check/kernels.py` sets. A translated program that you compile yourself needs the variable too): the pilot modules and the rules fixture against Haskell. It also runs `check/io` (a whole program
   in `IO`, with loops of 1,000,000 rounds), `check/file` (the system and the module `File`), `check/doc` (documents), `check/equal` (comparisons, and the ones that t5 refuses) and `check/store` (the type
   checker's store), all with the kernels in `kernel/`. With `--all` (4 minutes) also every module of the compiler: the subset, and the fully mapped declarations with the rest assumed. `check/assumed` has
   what else the assumed check stands on: `held.py` lists the functions that are
   checked by their signature only (the slow ones only with `--slow`; output to C does not need it). `check/issues` has small programs for defects found in the compiler.
   `python3 firmiana-tools/t5/check/port_diff.py <port>/src <out> MODULE...`: against the user's Elm in Elm port.

7. `t5 comparisons --hie DIR --out DIR`: `t5-comparisons.tsv`, every Eq and Ord that GHC gives a name at a type with a Map, a Set, a ByteString or a type
   that `T5.Equality` does not know in it, and whether Firmiana compares otherwise than Haskell. `translate` makes those UNMAPPED (R17). A type that
   compares the same goes into the lists of that module, after somebody has looked at it.
8. `t5 kernel-io --out FILE`: the module `Kernel.IO` with the types of `t5-io.tsv` and no bodies.

`kernel/` has the modules that are written by hand instead of translated, `.fmn` and their C. `kernel/Kernel/IO.fmn` with `t5_io.c` is the system (on Windows over
`t5_win_fs.c` and `t5_win_proc.c`: docs/notes/WIN-D.md), `Kernel/Serve.fmn` with `t5_serve.c` is the HTTP server of `reactor` (docs/notes/WIN-D4B.md; `firmiana-tests/t5/serve.py`), `Terminal/Develop/Serve.fmn` and `Terminal/Develop/StaticFiles.fmn` are `reactor`'s server and files (the files are C arrays that `assets.py` writes when the compiler is built: `t5_assets.c`, linked by e1build.py, winbuild.py and fixedpoint.py), `Kernel/Doc.fmn` and `Kernel/Ansi.fmn` are ansi-wl-pprint, `Builder/File.fmn` is `File`, `Compiler/Type/Store/Persistent.fmn` is the type checker's store (flat vectors, `docs/notes/T5-STORE.md`), and `Kernel/IORef.fmn` is `Data.IORef` (one operation in the compiler, `Firmiana.Mono.Cell`; C only). A program that uses them needs the
package `elm/bytes` and every `kernel/*.c` on the line of the C compiler, with `-I runtime` (`check/kernels.py` does this).

`held/` is a GHC plugin that makes this compiler compute at once what Firmiana computes at once: `test.sh WORK` (the plugin's own cases), `build.sh WORK UNMAPPED` (the compiler with it, `elmficHELD`), and
`compare.py REF HELD ELM_HOME WORK DIR...` (both compilers on every program below the directories). A crash, a loop or another output of `elmficHELD` alone is a place where the translated compiler would fail.
After a change of the plugin delete `WORK/held-tree`: GHC does not compile again for it.

`survey/` has the tables of steps 3 and 5 for `feat/t5-src2` (nothing that C needs is UNMAPPED). `t5-names.tsv` is the name table; a library name that is not in it is never guessed. `t5-io.tsv`, next to it, is the table of the `IO` actions (R23). `lib/` has the hand written Firmiana helpers it
refers to (`T5.Map`, `T5.Set`, `T5.Char`, `T5.Integer`, `T5.Show`, ...). `T5.Integer` needs `core-packages/cmditch/elm-bigint/BigInt.fmn` next to it.

`windows/` has the modules that replace others in the Windows build: `T5/FilePath.fmn`, checked by `firmiana-tests/t5/winpaths.py` against
`System.FilePath.Windows`. `firmiana-tests/t5/winbuild.py` makes `fmn.exe` from what `e1build.py` left, `winsmoke.py` compares it under Wine with a
Linux compiler (winnative.py: programs built, run and tested by `fmn.exe`, with the llvm-mingw of `tools/win-host`, or winstand.c in its place). The gate step `winself` (winself.py) does both. `windkit.py` packs a kit for a real
Windows. `t5_http.c` has WinHTTP below it there (`t5_win_http.c`) and libcurl elsewhere.
