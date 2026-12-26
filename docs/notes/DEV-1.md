# DEV-1: development builds

25 December 2026, `feat/dev1`. Measurements and the choice of passes: DEV-BUILD.md (branch `design/dev-build`).

| command | passes | C compiler |
|---|---|---|
| `fmn make X.fmn --output=prog` | development | `--cc`, `CC`, tcc, clang -O0, gcc -O0 |
| the same with `--optimize` | production | as before, -O2 |
| the same with `--debug` | production | as before, -O0 -g |
| `--output=x.c` | production | |
| `--output=x.c --dev` | development | |
| WebAssembly, JavaScript, `.gui` | as before; `--dev` is refused | |

A development build prints one line that says so and names `--optimize`. `fmn run` and `fmn test` build as `make --output=prog` does; `fmn run --optimize` runs the production build. Windows executables follow the same rule, with their own compiler at -O0.

**One setting.** `Firmiana.DevBuild` holds it; `Make` sets it once, before any pass runs. Each pass that a development build leaves out asks `production ()` beside its own `FIRMIANA_NO_` variable. The list is in the header of the module. The switches are functions of `()`: the self-hosted compiler evaluates plain top-level values when it starts, before the setting is made.

**tcc is skipped** when the program reaches `Concurrent` (tcc has no thread local storage, so all processes would share one thread) and when the project lists C sources, which may need more than tcc takes. `--cc=tcc` still forces it.

**Programs that need production.** Benchmarks and time limits pass `--optimize`. It refuses `Debug`; a program with `Debug` is built from `--output=x.c`.

**Gate `devbuild`** (`firmiana-tests/devbuild/run.py`): the table above; `--dev` C equals the C with all the switches set; 50 small loops at n, 2n and 4n against the production build (output, vector copies, instructions, stack); the acceptance suite and `firmiana-tests/programs` as development builds.

**Step `devself`**, after `fixedpoint`: the self-hosted compiler writes the same C, production and `--dev`, and builds the suite as development builds.

**Known limits.** tcc makes no tail calls: mutual recursion takes 32 bytes of stack a step, continuations 400, a recursive parser 3.4 to 4.3 KB an item.
