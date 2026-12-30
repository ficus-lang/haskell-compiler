# 7. Calling C

**New: this chapter and the C interface are open to change.** Tell us where it is wrong or hard.

<!-- guide: f-first/Main.fmn -->
```elm
extern "demo_add" add : Int -> Int -> Int
```

This line says: there is a function `add`, and it is written in C, under the name `demo_add`. Your program can call `add` as
it calls any other function.

A `.fmn` module can declare such functions. You write them in a small C file (the **shim**, the thin layer between
Firmiana and C) which includes `fmn_ffi.h` (a C header: the file that declares what the shim may use) and which the project
file names. **FFI** means "foreign function interface": calling code written in another language. This works for native, WASM
(WebAssembly) and Windows programs, not for JavaScript (7.7). You need to know some C to write a shim.

## 7.1 A first extern

In a new project (`fmn init`), replace `src/Main.fmn` with:

<!-- guide: f-first/Main.fmn -->
```elm
module Main exposing (main)

import Cli
import Console
import Io
import Task exposing (Task)


extern "demo_add" add : Int -> Int -> Int


main : Cli.Program
main =
    Cli.program Io.errorToString run


run : Task Io.Error Int
run =
    Console.printLine (String.fromInt (add 40 2))
        |> Task.map (\_ -> 0)
```

`"demo_add"` is the name of the C function, `add` the Firmiana name. Write the function in `c/shim.c`:

<!-- guide: f-first/c/shim.c -->
```c
#include "fmn_ffi.h"

int64_t demo_add(int64_t a, int64_t b) {
  return a + b;
}
```

(`int64_t` is C's 64 bit whole number, which is what a Firmiana `Int` is.)

There is nothing to copy: `fmn` finds the header in the download (`share/firmiana/include`). A `fmn_ffi.h` beside the
shim or in `include-dirs` wins over it, so delete an old copy. A `fmn` built from source, without `share/firmiana`, needs
`runtime/fmn_ffi.h` beside the shim.

Add a `"firmiana"` member to `elm.json`, after the other members (mind the comma before it):

<!-- guide: f-first/cffi.json -->
```json
    "firmiana": {
        "c-ffi": { "sources": ["c/shim.c"] }
    }
```

`fmn run src/Main.fmn` prints:

<!-- guide-out: f-first -->
```text
42
```

`--output=app` with `fmn make` writes a native program (`--optimize` for the fast production build). A project with C sources of
its own is never compiled by `tcc` (a small, fast C compiler) unless you ask for it with `--cc=tcc`: your C may need more
than `tcc` offers.

## 7.2 The project file

The `"c-ffi"` part above has these fields, all optional lists of strings; paths are relative to the project folder:

| field | meaning |
|---|---|
| `sources` | the shim files, each compiled on its own |
| `include-dirs` | `-I` folders for the shims |
| `cflags`, `ldflags` | extra flags for compiling a shim, and for linking |
| `libraries` | names for `-l` |
| `pkg-config` | packages whose flags `pkg-config` gives |

(`-I` and `-l` are options of the C compiler: `-I` adds a folder to search for headers, `-l` links a library. To **link** is
to join the compiled pieces into one program. `pkg-config` is a tool that knows the options a C library needs.)

Shims use the program's C compiler (`--cc`, `$CC`, else `cc`). Packages (libraries) cannot carry C yet, only applications.

## 7.3 Types

<!-- guide: f-types/Main.fmn -->
```elm
extern "demo_isqrt" isqrt : Int -> Maybe Int


extern "demo_divmod" divMod : Int -> Int -> ( Int, Int )


extern "demo_squares" squares : Int -> Vector Int
```

<!-- guide: f-types/c/shim.c -->
```c
/* Maybe Int: return 0 for Just (set *o), anything else for Nothing */
int demo_isqrt(int64_t n, int64_t *o) {
  int64_t r = 0;
  if (n < 0) return 1;
  while ((r + 1) * (r + 1) <= n) r++;
  *o = r;
  return 0;
}

/* a tuple: one out pointer for each part */
void demo_divmod(int64_t a, int64_t b, int64_t *q, int64_t *r) {
  *q = b == 0 ? 0 : a / b;
  *r = b == 0 ? 0 : a % b;
}
```

<!-- guide: f-types/c/shim.c -->
```c
/* a Vector result: allocate it, fill it, return it */
fmn_ffi_vec demo_squares(int64_t n) {
  int64_t *out;
  fmn_ffi_vec v;
  if (n < 0) fmn_ffi_crash("demo_squares: negative length");
  v = fmn_ffi_vector_alloc(FMN_EL_I64, (size_t)n, (void **)&out);
  for (int64_t i = 0; i < n; i++) out[i] = i * i;
  return v;
}
```

The three functions above return a `Maybe`, a tuple and a `Vector`. An **out pointer** is an argument through which C hands
back a result: the shim writes into the place it points to.

The compiler decides the C signature (the argument and result types) from the Firmiana type:

| Firmiana | C argument | C result |
|---|---|---|
| `Int`; `Int8` to `Int32`; `Word8` to `Word64` | `int64_t`; `int8_t` to `int32_t`; `uint8_t` to `uint64_t` | the same |
| `Float`; `Float32` | `double`; `float` | the same |
| `Bool` | `int`, 0 or 1 | `int`, non zero is `True` |
| `Char` | `uint32_t`, a code point | the same; invalid becomes U+FFFD |
| `String` | `const char *p, size_t n` | `fmn_str` from `fmn_ffi_string` |
| `Vector a`, `a` a number type above | `const T *data, size_t len` | `fmn_ffi_vec` from `fmn_ffi_vector_alloc` |
| `Bytes` | `const uint8_t *data, size_t len` | `fmn_ffi_bytes_t` from `fmn_ffi_bytes` |
| `( a, b )`, `( a, b, c )` | refused | `void`; out pointers after the arguments |
| `Maybe a` | refused | `int`, 0 is `Just`; an out pointer after the arguments |

Records, lists, custom types, functions and `()` are refused. (A **code point** is the number of a character.)

## 7.4 Strings, and who owns what

A shim that makes a new `String` ends like this:

<!-- guide: f-strings/c/shim.c -->
```c
  out = fmn_ffi_string(buf, n);   /* copies the bytes */
  free(buf);
  return out;
```

**Arguments are borrowed.** A `String`, `Vector` or `Bytes` argument is valid only during the call: do not change it, keep
the pointer or free it. A `String` is UTF-8 **without a terminating NUL** (the zero byte that ends a C string), so do not give
`p` to `strlen` or `fopen`.

**Results are new.** `fmn_ffi_string` copies your bytes (invalid UTF-8 becomes U+FFFD), so your buffer stays yours. Return
each vector from `fmn_ffi_vector_alloc` exactly once. Never free a result: the program does.

A plain `extern` must be **pure**: the result depends only on the arguments, nothing else happens, and it returns, because
the compiler may drop, reorder or repeat the call. With worker threads it can run on a worker (one of the threads that run
processes, chapter 8), so make it **thread safe**: correct when several threads call it at once.

## 7.5 Tasks

<!-- guide: f-task/Main.fmn -->
```elm
extern task "demo_getenv" getEnv : String -> Task String String
```

C with **effects** (it reads or changes something outside its arguments) is an `extern task`; it runs each time the task runs.
The shim returns 0 to succeed with `*ok`, any other value to fail with `*err`:

<!-- guide: f-task/c/shim.c -->
```c
/* 0: succeed with *ok. 1: fail with *err */
int demo_getenv(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  char name[256];
  const char *value;
  if (n >= sizeof name) { *err = fmn_ffi_string("name too long", 13); return 1; }
  memcpy(name, p, n);
  name[n] = 0;   /* a String argument has no NUL of its own */
  value = getenv(name);
  if (value == NULL) { *err = fmn_ffi_string("not set", 7); return 1; }
  *ok = fmn_ffi_string(value, strlen(value));
  return 0;
}
```

A value type `()` has no `ok` parameter, an error type `Never` no `err`. While the shim runs, timers and other processes of
that thread wait.

### A task that answers from another thread

<!-- guide: f-thread/Main.fmn -->
```elm
extern task async "demo_count" countPrimes : Int -> Task String Int
```

For long work, use `extern task async`: the shim gets a **token** `pt` (a ticket that stands for the waiting task), returns
`FMN_FFI_PENDING`, and the token is completed exactly once, later. The shim for `demo_count` starts a thread that counts
primes. First the header of the file:

<!-- guide: f-thread/c/shim.c -->
```c
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "fmn_ffi.h"

typedef struct { int64_t limit; fmn_ffi_pending pt; } Job;
```

Then the thread, which completes the token:

<!-- guide: f-thread/c/shim.c -->
```c
static void *work(void *arg) {
  Job *job = arg;
  int64_t found = 0;
  for (int64_t n = 2; n < job->limit; n++) {
    int64_t d = 2;
    while (d * d <= n && n % d != 0) d++;
    found += d * d > n;
  }
  fmn_ffi_succeed_int(job->pt, found);   /* allowed from any thread */
  free(job);
  return NULL;
}
```

And the function that Firmiana calls:

<!-- guide: f-thread/c/shim.c -->
```c
static int failed(fmn_str *err, const char *why) {
  *err = fmn_ffi_string(why, strlen(why));
  return 1;
}

int demo_count(int64_t limit, int64_t *ok, fmn_str *err, fmn_ffi_pending pt) {
  pthread_t thread;
  Job *job;
  (void)ok;   /* the result comes from the thread */
  if (limit < 0) return failed(err, "negative limit");
  job = malloc(sizeof *job);
  if (job == NULL) return failed(err, "no memory");
  job->limit = limit;   /* copy the arguments: they are gone after return */
  job->pt = pt;
  if (pthread_create(&thread, NULL, work, job) != 0) { free(job); return failed(err, "no thread"); }
  pthread_detach(thread);
  return FMN_FFI_PENDING;
}
```

Add `"cflags": ["-pthread"], "ldflags": ["-pthread"]` to `c-ffi` (the options for C threads). Counting below 100000, then
below -1, prints:

<!-- guide-out: f-thread -->
```text
9592
negative limit
```

On your own threads call only `fmn_ffi_succeed...`, `fmn_ffi_fail_...` and `fmn_post`; `fmn_ffi_string` and the other
builders belong to the program's thread. `fmn_ffi_on_cancel` tells the shim that the waiting process was killed.

## 7.6 Errors

A function that cannot give an answer has two ways to say so. Return `Maybe` when a pure function can fail, and fail the task with your error type in a task. For a state that cannot
happen, `fmn_ffi_crash("message")` ends the program, as `Debug.todo` does. A crash in C gets no help from Firmiana: build with
`--debug --output=app` and use `gdb` (the C debugger).

## 7.7 What does not work

- **JavaScript.** `--output=x.js`, `x.html` and `--debug` pages stop with `C FFI NOT AVAILABLE` if the program reaches an
  extern; so does `fmn make` of a page program when wasi-sdk is not found.
- **WASM** (`--target=wasm`): `extern` and `extern task` work, and the shims are compiled with wasi-sdk, so they can use only
  what WASI offers. `extern task async` is refused.
- **Windows** (`--target=win64`): all three kinds build, and their test cases passed on real Windows 11; Windows 10 is untested.
  The shims are compiled with llvm-mingw. `fmn_ffi_watch` takes other parameters there; see the header.
- **Tests:** `fmn test` builds your shims too, also with `--target=wasm`.
- `.elm` files cannot declare `extern`; C cannot call Firmiana functions.

## 7.8 What is checked, and what is not

**The signatures are checked.** `fmn` gives the C compiler, after each C source of the project file, the signatures that your
`extern` declarations need. If a function has another one, there is no program. Suppose `demo_add` takes `double`, and the
Firmiana type says `Int`:

```
-- C SIGNATURE MISMATCH --------------------------------------------------------

The C source c/shim.c has a function whose signature is not the one that its `extern` declaration
needs. The C compiler says:

    src/Main.fmn:9:9: error: conflicting types for ‘demo_add’; have ‘int64_t(int64_t,  int64_t)’
    ...
    c/shim.c:3:9: note: previous definition of ‘demo_add’ with type ‘int64_t(double,  int64_t)’
    ...

The declaration needs this C function:

    int64_t demo_add(int64_t, int64_t)
        for src/Main.fmn, line 9
```

(The messages are shortened here; their words are those of your C compiler.) This holds for `extern`, `extern task` and
`extern task async`, in every kind of build that compiles your C sources, `fmn test` included. The types must be the ones of 7.3 and 7.5:

- `const` counts: `char *p` for a `String` argument is an error, because C must not write to it.
- `int` for an `Int`, or `long long` where `int64_t` is a `long`, is an error too. Write `int64_t`.
- In a C++ source the functions must be `extern "C"`. clang also refuses one that is `noexcept`: leave that word out.

**Not checked:**

- an `extern` that your program does not reach from `main`;
- a function that is in none of your C sources and comes from `"libraries"`, `"ldflags"` or `"pkg-config"`. If its C type is not
  exactly that of 7.3, write a shim that calls it;
- a program that you write with `--output=NAME.c` and compile yourself.

**A fault in the C itself can still damage the program.** Writing into an argument through a cast, keeping its pointer, writing past
the end of a vector, using a bad pointer or freeing a result can corrupt the program far from the shim, and an endless loop in C
stops the whole program. Firmiana cannot see any of this. Test your shims, and build with `--debug` when something is wrong (7.6).
