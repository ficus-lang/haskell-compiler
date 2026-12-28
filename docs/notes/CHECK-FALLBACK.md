# CHECK-FALLBACK: a program that an internal checker refuses still compiles

Branch `feat/check-fallback` from integ/dec38 377471ef7.

The compiler checks its own optimisations (RcCheck, ReadOrderCheck, TakeCheck, KeepCheck, HoistCheck, RangeGuardCheck,
StrideGuardCheck, UnboxClosureCheck). A refusal means that a pass has a bug, not that the program is wrong. Until now `fmn` stopped
there. Now it starts itself again as a child process with that pass switched off, and the run that is accepted prints one line:

    Firmiana: an internal check refused an optimisation: takes of elements (TakeSet). Your program was compiled without it. Please report this, ...

## How it works

`terminal/src/CheckFallback.hs`; `Make.runOnce` gives the refusal back when the lock of elm-stuff is free, `Make.run` and `Run.run`
act on it. `fmn test`, the playground and the GUI build start `fmn make`, so they have it too.

- **The child** is the same executable with the same arguments (also `+RTS`), folder, input and output. Its environment has the switches of
  the pass (`FIRMIANA_NO_...=1`) and `FMN_CHECK_RETRY=GROUP:SWITCHES:FILE`. Its exit code is passed on.
- **Which pass:** the groups in the table `passes`. First those that the message points to, then the others, the last pass
  first, then all together. If that run is refused too, it prints the refusal and stops, as before. In a development build the groups that
  it leaves out anyway are skipped.
- **No loop:** a marked run starts no child. When it is refused it writes to FILE, says nothing and ends; the first process goes on
  with the next group. No exit code has a special meaning, since that of `fmn run` is the program's.
- **`fmn run`:** the whole command is run again, after stdout is the program's again. The program does not see the variables above.
- **Known** checks its own result and goes on without it, as before; now the same line is printed when the program is accepted, without
  a second run.
- **The C generator's** internal errors (`internal: ...`) are treated in the same way, its own rules first. What it says about a program that
  it does not support is an error, as before.
- **Not covered:** ReprCheck (it checks the specializer, which is required) and the JavaScript output, which has none of these passes.
- With `--report=json` the line is not printed: stderr is JSON there.

Nothing is kept in memory for this, and a compile without a refusal does nothing more than read a few variables.

Measured against elmficINTEG38 (user instructions, the same C). The compiler's own source, `+RTS -N1 -A64m`, two runs each: 342.8 and 343.6
billion before, 343.1 and 341.6 now; peak memory 2.20 to 2.29 GB before, 2.14 to 2.18 GB now. Do not count with `-xn` and threads: single
runs differed by 2.4%. fib, takeset, known15, slots: within the spread of the runs. During a second run the first process waits beside the child: it
collects its garbage first, since the refused build is of no more use.
With a planted fault in the compiler's own source and the default settings it falls from 2.8 to 1.1 GB, the child reaches 3.0 GB, and the largest
sum is 4.7 GB. With `-xn` it gives nothing back (2.4 GB; sum 4.5 GB).

The self-hosted compiler passes the parts `keep` and `commands` (`--self`), and `fmn.exe` under Wine the three checks in winnative.py. Both were
built by hand with the switch off, because of the finding below.

## FMN_STRICT_CHECKS=1

A refusal is an error at once. `gates.sh`, `gatelock.sh` and `nq/run.sh` set it, and so do the tests that plant faults. The name does not start with
`FIRMIANA_` because several tests remove those variables. Each script is tested alone, with the lines of the other two taken out.

## Tests

Step `checkfallback` (`firmiana-tests/checkfallback/run.py`). A planted fault is in the first run only; `FMN_KEEP_FAULTS=1` keeps it in the
children, where there still is such a site, so that the search for the pass is tested too. The self-hosted compiler: step `devself`; Windows: `winself`.
By hand: `--only faults --each 0 --programs all`, `--only groups --programs all`.

## Found by the strict switch: Known drops its result on the compiler's own source

With FMN_STRICT_CHECKS=1 the C step of the self-hosted compiler stops: `closed check: the result of the pass known functions (Known) has free variables`.
It is not new: elmficINTEG38 falls back in silence too (FIRMIANA_KNOWN_STATS=1: `closed-check-fallback` 1), so the self-hosted compiler is built
without the result of Known (ListFuse, InlineMatch and KnownAlt stay on). FIRMIANA_KNOWN_CHECK=1 lists 149 errors with three causes: `decoders_1` free in the copies of
`Builder.Reporting.Task.chain` and in all that calls them, `args` in a lambda of `Firmiana.Mono.ContainerMembers`, `chunk` in the lambda of
`Firmiana.JsOverlay.console`: the checker says that the owner of the lambda does not bind the name (why is not examined yet). Until Known is repaired, the steps that build
the self-hosted compiler (fixedpoint, devself, winself, pgwasm, pgpkgs) fail, as the switch means them to.
