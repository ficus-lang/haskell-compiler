# IO: the I/O model for command line programs (design note)

Design session (Opus 5.5), 29 Nov 2026, branch `design/io` from `ficus` `05bc97f4`. Read only except this note: nothing built
with cabal, no gate run, no shared file edited.

**Read:** EFFECTS-DESIGN 1.3, 1.5, 2, 3.3, 3.5, 3.6; E3-PORTS-DESIGN D11 to D15; T1-THREADING-DESIGN T1-D2 to D5, D13;
FFI-DESIGN (uncommitted, `design/ffi` worktree) all; `terminal/src/Run.hs`, `Native.hs`; PLAYABILITY-AUDIT (`audit/play`);
`runtime/fmn_sched.h` (the loop), `fmn_ports.h` (the runner), `fmn_bytes.h` (head). **Marks:** **[S]** read in a named source;
**[R]** checked by running `bin/elmficH1` in a scratch folder (`firmiana-tools/safe` does not exist in the workspace; `bin/` was used);
**[U]** unverified assumption.

**Decisions in force, not reopened:** effects through Task/Cmd with the Elm scheduler ported to C (E1, E2); ports carry `Json.Value`,
flags from `FMN_FLAGS`/`FMN_FLAGS_FILE` (E3 D11); `Concurrent` green processes on one scheduler, a blocked process does not keep the
program alive (T1-D13); FFI-D1 to D12 (`extern`, `extern task` sync/async, `extern type` handles with finalizers, blocking calls
accepted, no closures to C, JS refuses reached externs); `.elm` follows Elm 0.19.3 exactly; Console and FileSystem as library modules
(decisions line 56).

---

## 1. Starting point

- `main` on C must be a literal `Platform.worker { init = \flags -> ... }` [S EFFECTS 2; R: `main = prog (...)` where `prog` returns
  `Platform.worker {...}` fails with "the kernel function elm/core:Platform.worker ... is not supported" and "the only program shape
  supported in slice 1"].
- The loop is `fmn_sched_run`: it pops timers and sleeps with `nanosleep` until the next deadline; it ends when no timer is left and
  flushes stdout [S `fmn_sched.h` 650-691]. There is no `poll`, no watched fd and no `fmn_post` (E3 D14) in the runtime [S: grep].
- Clocks: `Time.now` is `CLOCK_REALTIME` ms, timers use `CLOCK_MONOTONIC`, `FMN_TIME=<ms>` gives a virtual clock [S `fmn_sched.h` 485-525].
- The standalone runner subscribes to every outgoing port and prints `<port>: <json>` (a `String` on a port named `output` as plain
  text), and feeds `FMN_PORTS_IN` lines to incoming ports [S `fmn_ports.h` 827-875].
- `fmn run F -- args` passes args as argv **and**, when given, as `FMN_FLAGS` (a JSON list of strings); it refuses args together
  with `FMN_FLAGS`/`FMN_FLAGS_FILE`, passes the exit code through, maps a signal death to 128+n [S `Run.hs`]. A built executable
  has argv but the runtime ignores it [S audit gap 1].
- `Bytes` exists on C as a raw vector of element size 1, borrowed arguments, owned results [S `fmn_bytes.h`]. `Vector Word8` uses
  8 byte slots until G30 (E3 D10), and `Vector` is missing on JS (audit P05).

What CLI programs lack (audit): argv, stdin, files, environment, exit code; output only through `port output` and `Debug.log`.

---

## 2. Program shape

| Option | What the user writes | For | Against |
|---|---|---|---|
| A. `Platform.worker` + I/O tasks | `init`, `update`, a `Msg` per result, `Cli.exit` | no new shape; streaming and timers natural | a ten line script needs a model and a Msg type |
| **B. Task main over a worker** | `main = Cli.program Io.errorToString run` with `run : Task Io.Error Int` | scripts read top to bottom; A still works; exit code is the result | needs the C path to accept one more `main` form |
| C. `main : Task e Int` directly | `main = run` | shortest | Elm's checker allows only `Program`/`Html`/`Svg` for `main`; changes the type checker, editor tools and the JS entry |

**IO-D1. Recommend B, with A kept.** `Cli.program : (e -> String) -> Task e Int -> Cli.Program` where
`type alias Program = Platform.Program () Model Msg` (opaque `Model`, `Msg`). It is ordinary Firmiana in the `Cli` overlay: a
`Platform.worker` whose `init` does `Task.attempt Finished run`, whose `update` on `Finished` calls `Cli.exit`. The C generator
accepts `main = Cli.program f t` by unfolding that one known definition into the literal worker it already supports [U: that
`Spec.specWorker` can unfold a known top level definition; else `Cli.program` becomes a recognised kernel shape].

**Amendment (30 Nov, decided): IO-a starts with a spike.** Before any other IO-a work, check that
`main = Cli.program errToString run` with `run : Task e Int` reaches the C path as a worker. Named fallback if it does not:
**`Cli.program` as a recognised shape** (Spec matches `main = Cli.program f t` by its canonical name and builds the worker itself,
no general unfolding). If even that fails, IO-a stops and reports the fallback and its cost before going on. A worker program
(A) uses the same task API through `Task.attempt` and ends with `Cli.exit` or by the existing end rule.

**IO-D2. Exit code.**
- `Cli.program`: the program ends **when `run` finishes**, even if timers, `Concurrent` processes or a pending stdin read remain (Go's
  and Haskell's rule; they are killed by teardown). `Succeed n` exits with `n`.
- `Cli.exit : Int -> Task x a` (never resumes) works from any process and from a worker's `update`: flush stdout, teardown, exit.
- A worker that ends by the loop rule (nothing left to wait for) exits 0 as today.
- The OS keeps the low 8 bits (`exit 256` is 0) on C and on node alike; documented, not checked.

**IO-D3. Uncaught failure.** `run` failing with `e`: flush stdout, write `f e` and a newline to stderr, exit 1. Crashes
(`Debug.todo`, array bounds, port decode, `fmn_ffi_crash`) keep today's exit 1 without teardown. `SIGPIPE` is ignored and a write to
a closed stdout ends the program quietly with 141 (what `prog | head` users expect from C tools). Other signals keep the default
action (`fmn run` reports 128+n). Signal handling as a `Sub` is later (IO-g).

**IO-D4. `.elm` workers on C: Elm semantics, plus the standard runner conventions.** A `.elm` program cannot import `Cli` (the
FICCUS ONLY check, T1a O6 [S]). Its whole I/O is ports, so the runner of a standalone executable gives fixed meanings, all of which a
node harness can give too, so the program stays differentially testable against `elm0193`:
1. **flags**: `FMN_FLAGS`/`FMN_FLAGS_FILE` as now; otherwise the JSON list of `argv[1..]` (Run.hs's rule moved into the runtime, so a
   built executable and `fmn run` agree; `()` flags still accept anything; closes audit gap 5 for `List String` flags).
2. `port output : String -> Cmd msg` prints the line (exists); any other outgoing port prints `<port>: <json>` (exists).
3. new: `port exit : Int -> Cmd msg` sets the code and ends the program after the current turn.
4. new: `port input : (String -> msg) -> Sub msg` receives stdin lines when `FMN_PORTS_IN` is not set; EOF sends nothing more.
5. A node harness `firmiana-tests/io/ref/run.js` implements 1 to 4 for the JS of `elm0193` and of Firmiana.
Changing the meaning of a port named `exit` or `input` changes only Firmiana's own test runner output, not Elm behaviour.

**Amendment (30 Nov, decided): the conventions live only in the runner and the node harness.** Items 1 to 4 are behaviour of the
standalone runner (`fmn_ports.h`, the C `main`) and of `firmiana-tests/io/ref/run.js`; they never change the compiled output of a `.elm`
program. The JS (and C program text) that Firmiana emits for a `.elm` worker stays what it is today, so JS identity (jsid) against
`elm0193` stays identical.

**Amendment (30 Nov, IO-b, built): `port exit` ends the program at once**, not after the current turn. A value sent on it ends
the run where it is delivered, like `Cli.exit`: stdout flushed, the scheduler runs nothing more (the rest of the turn included),
teardown as at a natural end, the code's low 8 bits. Reason: the node harness can end an Elm program only with `process.exit`
inside the port's subscriber (Elm's scheduler drains synchronously; there is no hook at the end of a turn), so C does the same
and the two stay differentially equal. Which values of the same `Cmd.batch` come before the exit follows Elm's manager order
(tested: `iob-elm-exit-batch`, nothing printed before `exit 5` on elm0193 and on C). A value that is not an integer is printed
as on any other port. The runner code is `runtime/fmn_runner.h`, applied only to programs with flags or an outgoing `exit` port
(a worker with `List String` flags, such as dx0's Hello, therefore gets argv as flags and its C changes); the harness is
`firmiana-tests/io/elmrun.js` (not `ref/run.js`).
**Amendment (30 Nov, fix/iob-e3, decided):** item 1 stays (no argument and no `FMN_FLAGS` gives `[]`); `FMN_NO_FLAGS=1`, checked
after `FMN_FLAGS`/`FMN_FLAGS_FILE`, gives absent flags (`undefined`, Elm's `init()` without flags) on C, in `fmn_io.js` and in `elmrun.js`.

**Note (30 Nov, IO-b): elm0193 starves ports under a perpetual `Task.perform`.** A worker whose every `update` returns
`Cmd.batch [ Task.perform ..., port ... ]` without end never delivers a port value on node: no output at all, and an `exit`
in the same batches never fires (the program runs until killed). Differential tests must let the task chain end (as
`io-fizzbuzz`'s twin and `iob-elm-exit` do: the port value first in the batch, and a last turn with no task).

---

## 3. API surface (`.fmn` only modules)

**IO-D5. Modules.** `Cli` (program, exit, arguments, environment), `Console` (stdin, stdout, stderr), `FileSystem` (files and
directories; `File` is taken by elm/file), `Clock` (monotonic time), `Io` (the shared error type). The names follow decisions line
56. `.elm` modules importing them get FICCUS ONLY.

**IO-D6. Task style throughout.** Every operation is a `Task`; a worker turns it into a `Cmd` with `Task.attempt`/`perform`, as
FFI-D6 says for every effectful extern. No `Cmd` only operations (they cannot report errors or sequence). `Sub` sources (stdin lines,
signals) come later as an effect module overlay read like `Concurrent`'s (T1a O10 [S]).

```elm
-- Cli
program     : (e -> String) -> Task e Int -> Program
exit        : Int -> Task x a
arguments   : Task x (List String)          -- argv[1..]; the program name is separate
programName : Task x String                 -- argv[0] as given
getEnv      : String -> Task x (Maybe String)
environment : Task x (Dict String String)

-- Console
print       : String -> Task x ()          -- stdout, no newline
printLine   : String -> Task x ()
eprint, eprintLine : String -> Task x ()   -- stderr
writeBytes  : Bytes -> Task x ()
flush       : Task x ()
readLine    : Task Io.Error (Maybe String) -- Nothing at end of input
readChunk   : Int -> Task Io.Error (Maybe Bytes)   -- at most n bytes, Nothing at EOF
readAll     : Task Io.Error String
readAllBytes : Task Io.Error Bytes
isTerminal  : Stream -> Task x Bool        -- type Stream = Stdin | Stdout | Stderr
```

Arguments and environment are tasks because a pure value from C would be a zero argument extern, which FFI-D1 refuses; they are
constant for the run, so the cost is only syntax. No `setEnv`: process global mutable state that matters only with child processes
(later).

**IO-D7. Text and bytes.** `String` operations read UTF-8 and **fail** on invalid input with `InvalidUtf8 offset` (node's default
`'utf8'` decoding replaces silently; the JS twin uses `TextDecoder` with `fatal: true` so both backends fail alike [U: node 21's
behaviour, not run]). Binary operations use elm/bytes `Bytes`, not `Vector Word8`: it exists on C (1 byte elements) and on JS, has
`Bytes.Decode`, and is compact before G30. This needs one row in FFI-D2's table: `Bytes` as `const uint8_t *, size_t` (borrowed
view) and as a result built by `fmn_ffi_bytes(p, n)`. `Bytes <-> Vector Word8` conversions come with G30. Arguments, environment
names and values are repaired to U+FFFD (as FFI-D2 strings) [U: that node decodes argv the same way].

**Lines.** `readLine` strips a final `\n` and a `\r` before it; a last line without newline is returned; then `Nothing`. Mixing
`readLine` and `readChunk` is allowed: both read from one runtime buffer.

**IO-D8. One structured error type.**

```elm
type alias Error = { kind : Kind, code : String, op : String, path : Maybe String }
type Kind = NotFound | PermissionDenied | AlreadyExists | NotADirectory | IsADirectory | NotEmpty
          | InvalidUtf8 Int | Closed | InvalidArgument | Other
errorToString : Error -> String     -- "readText src/a.txt: not found (ENOENT)"
```

`code` is the symbolic errno (`"ENOENT"`), which is also node's `err.code`; numeric errno differs between systems. `errorToString`
is Firmiana code over the fields, never `strerror` (libc wording differs from node's), so C and JS print the same text. The C shims
return the errno as `Int` (FFI-D6 error type) and the overlay maps it with one table shared with the JS twin.

**IO-D9. Output buffering.** stdout is the C `FILE *` that `Debug.log` already uses, so their order is kept. Buffered by stdio's
rule (line buffered on a terminal, fully buffered otherwise); flushed before every wait of the loop (exists), before every stdin read,
before any stderr write, at exit and before a crash message. stderr unbuffered. `print` cannot fail (`Task x ()`); EPIPE is IO-D3's
141. On node the twin writes with `fs.writeSync(1, ...)`, which is synchronous for files and pipes [U], and ends with
`process.exitCode` plus teardown rather than `process.exit`, so no output is lost.

**Amendment (28 Dec 2026, POST57-FIX): `Cli.exit` on node** (`runtime/fmn_exit.js`, a chunk that only a program that reaches `Cli.exit` gets).
`process.exit` inside a step can hang on node 26 (nodejs/node 67596: it joins a V8 compile thread that waits for a garbage collection of the
main thread), so it is called 10 ms later, when the event loop has done that collection (from `setImmediate` 3 of 470 runs still hung). The program still ends at `Cli.exit`: the scheduler's queue hands out no process any more, the process that called it
waits for ever, and a value sent into a port reaches no `update`. EPIPE (141) in such a program ends the same way. JavaScript that is not
the program's (a harness that called `init`) runs on to the end of its turn. A program that uses `Console` without `Cli.exit` keeps
its JavaScript, so there EPIPE still calls `process.exit` inside the step.

---

## 4. The scheduler and blocking

**IO-D10. A `poll` loop; stdin is an asynchronous extern task; files stay synchronous.**

- The `nanosleep` in `fmn_sched_run` becomes `poll(fds, n, timeout)` with the next deadline as timeout, over the watched fds and a
  wake fd (self pipe; `eventfd` is Linux only). This is the wait E3 D14 already asks for; `fmn_post` (E3 D14) comes in the same step.
  Under `FMN_TIME` the virtual clock advances only when no fd is ready (`poll` with timeout 0 first) [U: deterministic enough for the
  stdin tests, which use pipes filled before start].
- New runtime API, loop thread only: `fmn_loop_watch(fd, POLLIN, cb, env)` / `fmn_loop_unwatch`. A watched fd is an event source: the
  loop keeps running while one is watched (for a worker; `Cli.program` ends at IO-D2 regardless).
- `readLine` etc. are `extern task async` shims: if the runtime buffer already answers, complete at once; else watch fd 0, and on
  `POLLIN` `read` once into the buffer and complete or re-watch. **No `O_NONBLOCK` on inherited fds** (it is a property of the file
  description shared with the shell): after `POLLIN` one `read` of a pipe or terminal does not block; a regular file redirected to
  stdin is always ready and reads at disk speed. Kill of the waiting process cancels the watch (FFI-D6 cancel).
- **Files** (`FileSystem`) are `extern task` synchronous: `poll` does not apply to regular files, and a local read does not wait in a way
  the loop could use. They block every process briefly (FFI-D6, accepted). A slow file system (NFS, FUSE) is the case for moving them
  to a host thread through `fmn_post` later (T1b's pool); the API does not change.
- **What FFI-e provides:** the `extern task` sync and async forms, the pending token, `fmn_ffi_succeed/fail`, cancel on kill and the
  re-entrancy check. **What IO adds:** the poll wait, the fd watch, the wake fd, the stdin buffer, the conventions of 2.

**As built (IO-c):** `runtime/fmn_loop.h` holds `fmn_post` (moved from `fmn_ffi_async.h`), `fmn_loop_watch`/`unwatch` and the poll wait
(wake fd plus watched fds); `Firmiana.Mono.Loop` patches the scheduler only in programs with an async extern task or the runner's stdin
lines, so other programs' C is unchanged. A due timer polls the watched fds once first. Console's `readLine`, `readChunk`, `readAll`,
`readAllBytes` are `extern task async` shims (`runtime/fmn_stdin.h`, node `fmn_stdin.js`) over one buffer: an answer the buffer (or a
ready fd 0) gives finishes at once; else the request queues (answered in order) and fd 0 is watched. A kill drops the request, not
the bytes. End of input is sticky. readChunk gives what is buffered (at most n; n < 1 is `InvalidArgument`); readLine's
`InvalidUtf8` offset is within the line, and the line is consumed. Runner convention 4: stdin lines on `port input` (U+FFFD repair,
as node) when `FMN_PORTS_IN` is unset; `elmrun.js` does the same. **FMN_TIME, split rule (decided 1 Dec):** ready input on watched fds
is taken (poll, timeout 0) before the clock moves; input must be supplied up front (a file, a here-string, a written and closed
pipe), and a live slow producer is not deterministic. A pending host thread token holds the clock until its completion is applied,
so a timer racing a host thread fires after it; a host thread that waits for a program timer must declare it with `fmn_ffi_no_hold(pt)`, else it never finishes under FMN_TIME.
**WASM:** Console reads are refused at `make` (blocking reads would stall every process; no threads for the token path); `port input` works on a WASI command (poll on fd 0, checked under wasmtime). A closed stdin is the end of input on C (EBADF) and node
(which reopens fd 0). An answer posted to a reader that is killed before it is applied puts its bytes back at the front of the buffer.
node reads through `process.stdin`, paused and unref'd while no read waits, so a killed read does not keep it alive. **Closed (FFI-hold,
1 Dec):** a host thread that waits on a program timer deadlocked under FMN_TIME (the runtime cannot see what a thread waits on); the
shim now declares it with `fmn_ffi_no_hold(pt)` (FFI-DESIGN, as built FFI-hold), after which its token does not hold the virtual clock. Cases `ffihold-*`.

---

## 5. Files and environment

**IO-D11. `FileSystem`: whole file operations first, handles second.**

```elm
readText   : String -> Task Io.Error String        readBytes  : String -> Task Io.Error Bytes
writeText  : String -> String -> Task Io.Error ()  writeBytes : String -> Bytes -> Task Io.Error ()
appendText : String -> String -> Task Io.Error ()  appendBytes : String -> Bytes -> Task Io.Error ()
exists     : String -> Task x Bool
metadata   : String -> Task Io.Error { kind : EntryKind, size : Int, modified : Time.Posix, mode : Int }
listDirectory : String -> Task Io.Error (List String)     -- names, sorted by byte order (readdir order is not portable)
createDirectory, createDirectoryAll, removeFile, removeDirectory : String -> Task Io.Error ()
rename     : String -> String -> Task Io.Error ()

-- handles (FFI-c)
open  : String -> Mode -> Task Io.Error Handle     -- Mode = Read | Write | Append | ReadWrite
readSome : Int -> Handle -> Task Io.Error (Maybe Bytes)
readLineFrom : Handle -> Task Io.Error (Maybe String)
write : Bytes -> Handle -> Task Io.Error ()
close : Handle -> Task x ()
```

Paths are `String` (UTF-8; a path that is not UTF-8 on disk shows as U+FFFD and cannot be reopened: documented). New files get mode
0666 less the umask; `setPermissions` is later. `removeDirectory` removes only an empty directory; recursive removal is a library
function over the primitives, not a primitive. Write is not atomic; `writeAtomic` (temp file plus rename) is a library function.

**As built (IO-d):** overlay/Io.fmn and overlay/FileSystem.fmn, shims runtime/fmn_fs.h (emitted only by programs that reach one,
after the FFI runtime) and node twins runtime/fmn_fs.js (Firmiana.Mono.FileSystem, Firmiana.JsOverlay). A shim's error is an index of one
errno table (C: a switch on errno; node: `err.code`), mapped to `Kind` and the name by `Io.fmnFromCode`; `-1 - offset` is
`InvalidUtf8 offset` (code `EILSEQ`); an errno outside the table is `UNKNOWN`/`Other`. `rename`'s error path is the source. Deviations:
the file removal is `removeFile` (as listed above); `metadata` follows links and gives `{ kind : EntryKind, size, modified, mode }` with
`type EntryKind = File | Directory | Special`, `mode` the permission bits; the `Bytes` operations exist only when elm.json lists
elm/bytes and `metadata` only when it lists elm/time (Make writes the overlay without them otherwise, so text only programs need no
new dependency); an empty path fails with ENOENT and a path holding NUL with EINVAL on every backend. WASM (WASI): `mode` is always 0;
names that are not UTF-8 and modification times before 1970 cannot be tested under wasmtime (it fails the readdir, it panics).

**IO-D12. Environment and arguments** as in 3: `arguments` excludes the program name, `programName` gives `argv[0]`; under
`fmn run` that is the temporary executable's path [S `Run.hs`], so tools that print their name should use a literal.

---

## 6. Time

**IO-D13.** `Time.now`, `Time.here`, `Time.every` and `Process.sleep` stay Elm's, as implemented by E2 (wall clock in ms, the node
delay rules, fixed zone offset). New: `Clock.monotonic : Task x Float`, milliseconds with a fraction, from `CLOCK_MONOTONIC` on C
and `performance.now()` on node (same type, unrelated origins; only differences are meaningful). Under `FMN_TIME` it follows the
virtual loop clock. Sleeping is `Process.sleep`; no other sleep (a blocking sleep would stall every process).

---

## 7. JS parity (node) and C only parts

**IO-D14. One API, two implementations; the runtime's own externs have JS twins.** The overlays are Firmiana code over `extern task`
declarations whose C shims live in a new `runtime/fmn_io.h` (emitted only when used), and whose JS twins live in `runtime/fmn_io.js`,
substituted by the JS generator as `fmn_conc.js` is today (T1a [S]). FFI-D9's refusal therefore applies to user and package externs,
not to runtime owned modules. The JS twins need node (`fs`, `process`); in a browser the first I/O call crashes with "Console and
FileSystem need node" (a check of `typeof process`).

| Part | C | node | note |
|---|---|---|---|
| program shape, exit, args, env | yes | yes | |
| stdout, stderr, flush | yes | yes | |
| stdin lines, chunks | `poll` + read | `fs.readSync` after a readable event [U] | same results; timing differs |
| files, directories | POSIX | `fs.*Sync` | `listDirectory` sorted on both |
| errors | errno names | `err.code` | same `Io.Error` |
| `Clock.monotonic` | yes | yes | origins differ |
| `isTerminal` | `isatty` | `stream.isTTY` | |
| file handles | FFI-c handle | object with an fd | finalizer only on C (IO-D15) |
| `FMN_TIME`, `FMN_STATS`, shuffle | C only | - | as T1a |
| worker thread offload | later, C only | - | |

---

## 8. Reference counting and ownership

**IO-D15.**
- **Buffers.** Write arguments (`String`, `Bytes`) are borrowed for the call (FFI-D3); the shim copies nothing for a sync write
  (`fwrite` from the view). Read results are fresh owned objects built by `fmn_ffi_string`/`fmn_ffi_bytes`, so the next operation can
  reuse them in place. The stdin buffer is plain `malloc` memory owned by the runtime, never a Firmiana object.
- **Handles** are FFI-c `extern type Handle` objects (inline payload: the fd and a read buffer). `close` is explicit and idempotent
  (a second close does nothing); operations after `close` fail with `Closed`. The finalizer closes a handle that is dropped while open
  (safety net; `FMN_STATS` counts these as "closed by finalizer" so tests can find forgotten closes). Because FFI-D4 forbids pure
  externs from mutating handle payloads, all handle operations are `extern task` (effectful), which may mutate the payload.
- **Teardown.** `Cli.exit` and the natural end flush stdout, run E2/T1 teardown (kill processes, drop mailboxes and timers), then
  `FMN_DROP_ALL` runs remaining finalizers (open handles close), so `--rc` still shows live 0. A crash skips teardown; the OS closes
  fds.
- stdin, stdout and stderr are not handles and cannot be closed in this version.

---

## 9. Decisions, in recommendation order

| # | Recommendation | Reason |
|---|---|---|
| IO-D1 | `Cli.program errToString run` over a literal worker; workers keep working | scripts read top to bottom without a type checker change |
| IO-D2 | exit code = result of `run`; `Cli.exit` from anywhere; `run` ending ends the program | one clear rule, as Go and Haskell |
| IO-D3 | failure: message on stderr, exit 1; crash unchanged; SIGPIPE quiet 141 | matches C tool conventions |
| IO-D4 | `.elm` workers: Elm semantics; runner gives argv as flags, `exit` and `input` ports; node harness the same | CLI use for `.elm` that stays differentially testable |
| IO-D5 | modules `Cli`, `Console`, `FileSystem`, `Clock`, `Io` | decided names; `File` is elm/file's |
| IO-D6 | Tasks only; Subs later as effect overlays | one style; errors and sequencing work |
| IO-D7 | String reads fail on invalid UTF-8; binary is `Bytes`; FFI-D2 gains a `Bytes` row | no silent damage; Bytes exists on both backends |
| IO-D8 | `Io.Error` record with `Kind`, errno name, op, path; text built in Firmiana | equal text on C and node |
| IO-D9 | stdout shares `Debug.log`'s FILE, stdio buffering, flushed at waits, reads, stderr writes, exit | order kept, fast pipes |
| IO-D10 | `poll` loop with fd watch and wake fd; stdin async; files sync | no stall on stdin; files cannot be polled |
| IO-D11 | whole file ops and directories first; handles in a later slice | most programs need only the first |
| IO-D12 | `arguments` without the program name; `programName` separate | as asked; avoids `List.drop 1` everywhere |
| IO-D13 | Elm time unchanged; `Clock.monotonic` in Float ms | `performance.now` parity, 64 bit safe on JS |
| IO-D14 | runtime externs with JS twins in `fmn_io.js`; browser call crashes | one API on both backends |
| IO-D15 | borrowed writes, owned reads, explicit idempotent close, finalizer as safety net, teardown closes | `--rc` live 0 stays a gate |

---

## 10. Slices

All Sonnet. Sizes are Haskell / C / Firmiana+JS / tests. Every slice runs the standard gates: ASan+UBSan on the new tests, `--rc` live
0, `FMN_DROP_ALL`, a tcc build, a3b identity (C text of programs without I/O unchanged), JS identity 28, suite 16/16, attach, types,
effects e1 to e3, t1a.

| Slice | Content | Needs | Size | Tests and specific gate | Review |
|---|---|---|---|---|---|
| IO-a | spike first (IO-D1 amendment); `Cli.program` shape in Spec/CGen and the JS entry; `Cli.exit`; `Console.print*`, `eprint*`, `flush`; flush rules; SIGPIPE 141; JS twins | FFI-a, FFI-e (sync) | 300 / 150 / 250 / 20 | C and node give equal stdout, stderr, exit code; FizzBuzz as `.fmn` equals the `.elm` worker's output under elm0193 | short (exit and teardown) |
| IO-b | `arguments`, `programName`, `getEnv`, `environment`, `Clock.monotonic`, `isTerminal`; runner conventions IO-D4 1 and 3; node harness | IO-a | 50 / 150 / 200 / 20 | **differential**: `.elm` workers with argv flags and `port exit` under elm0193 + harness against C; non-UTF-8 argv | no |
| IO-c | `poll` loop, wake fd, `fmn_loop_watch`, `fmn_post` (E3 D14); stdin buffer; `readLine`, `readChunk`, `readAll*`; runner convention 4 (`input` port) | IO-a, FFI-e (async), FFI-b | 100 / 400 / 200 / 30 | pipes, files, `/dev/null`, `\r\n`, no final newline, kill during a read, `Concurrent` process ticking while main waits on stdin; **differential** `.elm` line filter vs elm0193 + harness | **yes** (scheduler) |
| IO-d | `Io.Error`, errno table (C and JS), `FileSystem` whole file ops, directories, `metadata`; FFI-D2 `Bytes` row | IO-a, FFI-b | 100 / 350 / 350 / 40 | temp directory fixtures; every `Kind` provoked (ENOENT, EACCES as non root, EEXIST, ENOTDIR, EISDIR, ENOTEMPTY); invalid UTF-8; C and node equal | no |
| IO-e | `FileSystem` handles: `open`, `readSome`, `readLineFrom`, `write`, `close`, finalizer counter | IO-d, FFI-c | 50 / 250 / 150 / 25 | forgotten close closed by finalizer, live 0; close twice; use after close | short (handle RC) |
| IO-f | guide page `docs/guide/` for CLI programs; port of 2 benchmark programs that wait for I/O (fasta, reverse-complement) | IO-c, IO-d | 0 / 0 / 400 / bench | outputs equal the published expected outputs; timing recorded | no |
| IO-g (later) | `Console.lines` and `Cli.onInterrupt` as `Sub`s (effect overlay as `Concurrent`); file ops on a host thread | IO-c, T1b | - | - | yes |

Estimate: IO-a to IO-f six Sonnet sessions, two short Opus reviews and one full one (IO-c). IO-a can start as soon as FFI-a and the
synchronous half of FFI-e are merged; if FFI-e slips, IO-a and IO-b can use runtime kernels with the same signatures and switch later
(only the C side changes).

---

## 11. Unverified, to check in the named slice

1. `Spec` can unfold `Cli.program` to the literal worker (IO-a); otherwise a recognised shape.
2. node: `TextDecoder` fatal behaviour, argv decoding of invalid UTF-8, `fs.writeSync` on pipes synchronous, reading stdin
   synchronously after a readable event without losing data (IO-a to IO-c).
3. tcc accepts `<poll.h>` and the self pipe code (IO-c). **Checked (IO-c):** `tcc ... -lpthread` builds and runs the cases `ioc-lines`, `ioc-tick`.
4. `FMN_TIME` stays deterministic with fds in the wait (IO-c). **Checked (IO-c)** under the split rule above: `ioc-time-timeout`, `ioc-time-input`, `ffic-time-race`.
5. The JS generator's substitution used for `fmn_conc.js` takes a second runtime file without new machinery (IO-a).
6. FFI-c payloads can hold a read buffer inline or need a pointer (IO-e).

## 12. Proposed shared file entries (not applied)

Decisions: "PROPOSED (29 Nov, `docs/IO-DESIGN.md` on `design/io`) IO-D1 to IO-D15: CLI programs as `Cli.program errToString run`
over a worker, exit code from the result or `Cli.exit`; modules Cli, Console, FileSystem, Clock, Io; Tasks only; `Bytes` for binary and a
`Bytes` row in FFI-D2; structured `Io.Error`; a `poll` loop with stdin as an async extern task and synchronous files; runtime externs
with node twins; runner conventions for `.elm` workers (argv as flags, `exit` and `input` ports), in the runner and the node harness only." Checklist: IO-a to IO-f after FFI-a
and FFI-e; IO-g later.
