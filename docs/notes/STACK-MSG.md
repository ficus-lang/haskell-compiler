# STACK-MSG: a program that runs out of stack says so

25 December 2026, `fix/stack-msg` from `fix/vec-task` b142955c3. Runtime only.

A recursion that is not a tail call and goes too deep ended the program with a segmentation fault (exit 139) and no message. Now it writes

    This program ran out of stack, most likely because a function calls itself too deeply (recursion that is not a tail call).

to stderr and ends with exit code 1, as other runtime errors do. With `FMN_DEV` defined, a second line suggests `--optimize`.

## How

`runtime/fmn_stack.h`, emitted after `fmn_win.h` and `fmn_win_out.h` and before `fmn_rt.h`.

| thread | where it is guarded |
|---|---|
| the program thread | `fmn_run_main` (`fmn_rt.h`, `fmn_win.h`), also when it has to use the first thread |
| the workers | `fmn_mt_worker_entry` |
| a GUI host's thread | from `fmn_rx_start` to `fmn_rx_stop` |

**Linux and macOS.** A SIGSEGV handler on an alternate stack. The end of the thread's stack is written at the start of that alternate stack, where the handler finds it through `sigaltstack`, so no thread local storage is needed (tcc). It speaks only when both the fault's address and the stack pointer are at that end: at most 1 MB below it or 64 KB above it. Any other fault gets the default action back and happens again: exit 139, with its core dump. On processors other than x86-64 and arm64 only the address is tested.

**Windows.** A vectored handler for STATUS_STACK_OVERFLOW, with 64 KB kept for it by `SetThreadStackGuarantee`. It answers only for the guarded threads.

**Left alone.** Sanitizer builds, WebAssembly, `FMN_STACK_MB`, and a process that already has a SIGSEGV handler or an alternate stack for the thread. `-DFMN_NO_STACK_MSG` turns it off.

**Guard area.** 64 KB instead of one page below the stacks that the runtime makes, so that a function with a large frame cannot step over it into the stack of another worker. It is address space only; the usable stack is the same.

**Cost.** Ten system calls when a program starts, no more than 0.04 ms (within the noise of 300 runs), and nothing afterwards.

## Limits

- Output that is still in stdout's buffer is lost, as it was: the handler cannot flush safely.
- A thread that a C shim starts itself is not guarded. It runs no Firmiana code. It crashes as before.
- macOS was written from the documentation and not run.

## The hint of a development build (needs the compiler; not done)

DEV-1 knows the kind of build in Haskell only. The smallest way to tell the runtime: in `Firmiana.Mono.CGen.Program`, beside `#define FMN_RC 1` at the top of the C text, emit `#define FMN_DEV 1` when `Firmiana.DevBuild` says development. The runtime tests that name already. A flag on the C compiler's command line would miss `--output=x.c --dev`.

## Tests

`firmiana-tests/stackmsg/run.py`, gate step `stackmsg`. `probe.c` covers the faults that must not be reported: a null pointer, a write to a constant, an address at the end of the stack while the stack is nearly empty, a signal sent by a process, a fault in a shim's thread, a host's own handler. The Firmiana programs recurse without end, or read a null pointer, on each kind of thread.

`firmiana-tests/stackmsg/bin` holds wrappers of the C compilers that put this tree's runtime into the C of a compiler built before it (`splice.py`). With that directory first in PATH a gate tests the runtime without a compiler build. A gate that edits the C text before it compiles it (`mtf1`) takes `firmiana-tests/stackmsg/elm` as its compiler; for `win`, FIRMIANA_MINGW names a copy of llvm-mingw whose clang is the wrapper. The two new lines in `CRuntime.hs` name the file; no compiler was built with them on this branch.
