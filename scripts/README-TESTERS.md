# Ficus @VERSION@: private pre-release

Ficus (`.fic`) is an Elm-syntax language, back-compatible with Elm 0.19.x, that compiles to C and JavaScript (and WebAssembly).
This is a private test build. Please do not pass it on.

## Requirements

- Linux x86_64 (built on Fedora).
- A C compiler on the PATH: gcc (or clang, tcc; or name one with `--cc=PROG` or `CC=PROG`).
- Shared libraries libgmp, libz and libtinfo (Fedora: `gmp`, `zlib-ng-compat` or `zlib`, `ncurses-libs`; Debian/Ubuntu: `libgmp10`, `zlib1g`, `libtinfo6`).
- Network access to https://package.elm-lang.org the first time you start a project: the packages are cached in `~/.ficus`
  (override with `FICUS_HOME`). Elm's `~/.elm` is never touched.
- Optional, for `--target=wasm`: wasi-sdk 34.x, in `$WASI_SDK_PATH`, else `<bin>/../share/ficus/wasi-sdk`, else `/opt/wasi-sdk`.
- Optional: node, for `ficus repl` and for running JavaScript output.

## Quickstart (three steps)

```
export PATH=$PWD/bin:$PATH            # from the unpacked directory
mkdir hello && cd hello && ficus init   # answer y; writes elm.json, src/Main.fic
ficus run src/Main.fic                  # builds a native program, runs it, exits with its code
```

Also: `ficus make src/Main.fic --output=main.html` makes a web page; `--output=NAME` (no extension) makes a native executable.
The full text is `docs/guide/01-quickstart.md`.

## What Ficus adds to Elm

- 64 bit `Int`, UTF-8 strings with code point `Char`s, total division and powers (see chapter 4).
- Functions attached to a type (`where` blocks, constraints) and derived members (chapter 2).
- `Vector`, a flat array updated in place when unique, and sized integers (chapter 3).
- Native C output with reference counting (no tracing GC), plus WebAssembly (WASI) and JavaScript.
- Command line programs: `Cli.interact`, `Cli.program`, tasks, `FileSystem`, stdin and stdout (chapter 6).
- C FFI (`extern`), and threads and concurrency in native programs.

## Targets and limits to know

- Http and File on WASM need the browser host. A WASM command that uses Http exits with code 1 and a message saying so.
  Native C refuses both; use `FileSystem` there.
- The `elm-explorations/markdown` package works for JavaScript output only.
- `ficus version` prints the Ficus version, commit and date (also the head of `ficus --help`). `ficus --version` prints
  `0.19.3` on purpose: it equals Elm's, so tools that parse Elm's version keep working.

## Known rejects

Ficus rejects `elm-markup` 3.0.1. Elm 0.19.3 accepts that package only because of a type checker bug; Ficus does not
copy the bug, so you get a type error there. Other differences from Elm are listed in chapter 4.

## Where to report problems

Send reports to the person who invited you. Please include:

- the output of `ficus version`,
- the target (C, WASM or JavaScript),
- the smallest program that shows the problem,
- the command you ran, and the whole output.

## Known limits

See `docs/guide/04-differences-from-elm.md` (chapter 4) for what differs from Elm and what is not done yet.
In short: no `ficus test`; Http and the browser kernels have no native (C) output; some features are native only.
