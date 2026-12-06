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

## Where to report problems

<REPORT-CONTACT: placeholder, to be filled in before sending>

Please include `ficus --version`, the command, the program and the whole output.

## Known limits

See `docs/guide/04-differences-from-elm.md` (chapter 4) for what differs from Elm and what is not done yet.
In short: no `ficus test`; Http and the browser kernels have no native (C) output; some features are native only.
