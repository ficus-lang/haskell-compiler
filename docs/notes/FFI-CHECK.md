# FFI-CHECK: a shim whose signature differs from its extern is an error

29 Dec 2026, branch feat/ffi-check from integ/dec40 fbd685eec. Before, such a program was built and gave garbage.

## How

- `Firmiana.Mono.ExternCheck` (new): the prototype of each user extern that the program calls, in the types of fmn_ffi.h, and the text of
  the check header. Declared externs are read from the canonical modules (type, row and column of the symbol); the ones that are called are
  those with a prototype in the generated C. The generated C itself does not change.
- `ShimCheck` (new): writes `externs.h` beside the objects of the shims. Each source is compiled as before; then the C compiler reads
  (`-w -fsyntax-only`) a unit of two lines, the shim by its absolute path and the header. After the shim, because a
  `#define _GNU_SOURCE` at its top must come before the first system header. A unit that fails is C SIGNATURE MISMATCH with its messages.
- The first version compiled the shim through the unit, once. clang then leaves out warnings (an unused static function or variable is
  reported in the main file only), so a shim's messages changed. The second reading has no such effect on messages, objects and debug
  information.
- `CcMessages` (new): the C compiler with its messages in a file; Native, Wasm and Win64 take it in `compileUnit`.

## Choices

- The header never includes fmn_ffi.h, which may be beside another shim only. When the shim has not included it, its four types are macros.
- Each name is in parentheses, so that a macro of the shim with that name is not used.
- `#line` and spaces put the name at the row and the column of the symbol in the .fmn file; gcc then shows that line.
- fmn_str, fmn_ffi_vec and fmn_ffi_bytes_t are pointers to three structs now (all were `struct fmn_hdr *`): a String for a Vector is caught.
  A project with an older copy of fmn_ffi.h still builds, without that part of the check.

## Limits

- An extern that is not reached, a function from a library only, and `--output=NAME.c` have no check. Nor has a source that is not C,
  C++ or Objective-C by its extension, or whose path has a double quote.
- tcc names the line of the declaration, not that of the C function, and stops at the first error.
- clang wants `noexcept` in both declarations of a C++ function; a `noexcept` shim is refused by it.
- The types must be the same ones for the C compiler: `long long` for `int64_t` is an error on Linux.

## Results (29 and 30 Dec 2026)

- Faults in our own shims: one. `firmiana-tests/ffi/fixture/fixture.c` declared `fmn_port_send` with an fmn_str; its argument is the
  fmn_hv of fmn_ports_api.h (every call passed NULL). All other shims pass unchanged, also the 13 C kernels of the self-hosted compiler
  against its 101 externs (checked by hand: e1build.py compiles them itself, so they are not checked there).
- The self-hosted compiler: no new rule or kernel; the four modules translate with nothing left out. `e1smoke.py --only run` has a wrong
  shim: report and messages equal those of the Haskell build.
- Tests: firmiana-tests/ffi/check.py (six cases, 17 wrong signatures with cc and with tcc), firmiana-tests/test1/cffi.py (`fmn test`).
- Gates with bin/elmficFFICHK: ffi 114, guide 84 examples, io 86, dx0 36, err7 7, test1 17, hostrx 75, t1c4r 222 runs, e1p-identity, a3b-identity: 0 failed.
  The C of 57 FFI programs equals that of bin/elmficINTEG40 byte for byte.
