# Firmiana @VERSION@: public beta

Firmiana is a compiler (`fmn`) for a language with Elm's syntax that builds Elm 0.19 projects, and its own `.fmn` files, into
native programs (through C), WebAssembly and JavaScript.

[Elm](https://elm-lang.org) is a small functional language, made for web pages; you need not know it to start. This is a beta:
expect bugs, and expect some things to change.

## Requirements

- Linux on x86-64. `bin/fmn` is statically linked: it needs no shared libraries. Command line programs, WebAssembly and
  JavaScript were tried on Ubuntu 22.04, Debian 12 and Fedora 45.
- A C compiler and the C library headers, for native programs: `gcc` (Debian and Ubuntu: `gcc` and `libc6-dev`; Fedora: `gcc`),
  or `clang`, or `tcc`. `--cc=PROG` or `CC=PROG` names another one.
- `ca-certificates`, for the package downloads.
- Network access to https://package.elm-lang.org and https://github.com when a project first needs a package. Packages are kept
  in `~/.firmiana` (`FIRMIANA_HOME` moves it). Elm's `~/.elm` is never touched.
- Optional, for WebAssembly: wasi-sdk 34. Download `wasi-sdk-34.0-x86_64-linux.tar.gz` from
  https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34, unpack it, and set `WASI_SDK_PATH` to the unpacked folder (or
  put it at `/opt/wasi-sdk`).
- Optional: node, only for `fmn repl` and to run JavaScript output yourself.

## Unpack and set the PATH

In the folder that holds the download:

```
tar -xzf firmiana-@VERSION@-linux-x86_64.tar.gz
export PATH="$PWD/firmiana-@VERSION@-linux-x86_64/bin:$PATH"
fmn version
```

The last line prints the version (with its commit and date), then `based on Elm 0.19.3`. To keep the setting, add the `export`
line, with the full path of the folder, to your shell's start file. Keep the folder's layout: `fmn` finds its files in `share/`,
beside `bin/`.

## A first program

```
mkdir hello
cd hello
fmn init
```

Answer `y`. This writes `elm.json` and a starter `src/Main.fmn`. Save the following as `src/Hello.fmn`:

```elm
port module Hello exposing (main)


port output : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), output "Hello from Firmiana!" )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
```

Then build it and run it:

```
fmn make src/Hello.fmn --output=hello
./hello
```

It prints `Hello from Firmiana!`. `fmn run src/Hello.fmn` does both steps and leaves no program behind. Add `--optimize` to
`make` for a fast production build.

The starter `src/Main.fmn` is a web page, not a command line program: `fmn make src/Main.fmn` writes `index.html`, which you open
in a browser.

## WebAssembly

With wasi-sdk installed (see Requirements):

```
fmn make src/Hello.fmn --output=hello.wasm
```

writes a WASI program; with [wasmtime](https://wasmtime.dev) installed, `wasmtime hello.wasm` prints `Hello from Firmiana!`. For a
page, `fmn make src/Main.fmn` gives an `index.html` with WebAssembly inside (without wasi-sdk it gives JavaScript, and says so).

## An Elm project you already have

Run `fmn make` on its entry file, as you would `elm make`. If `elm.json` says `"elm-version": "0.19.1"`, change it to `"0.19.3"`.
For `.elm` files the JavaScript is Elm 0.19.3's, except where Firmiana repairs a bug of Elm (guide, chapter 4).

## What Firmiana adds

In `.fmn` files: 64-bit `Int`, sized integers, `Vector`, functions attached to a type, command line programs with files and
standard input, calls into C, and lightweight processes (`Concurrent`), which native programs run on several threads (guide 8.6).
`fmn test` runs the tests of a project, and `fmn playground` opens an editor in your browser.

## Desktop and Windows apps

`--output=NAME.gui` builds a desktop app, and `--target=win64` builds for 64-bit Windows from Linux; both need more software.
`fmn` says where to get what is missing. See `docs/DESKTOP-APPS.md` (desktop apps) and guide chapter 6 (Windows programs).

## The guide

`docs/guide/`, in this folder: start with `01-quickstart.md`; chapter 4 lists what differs from Elm and what is not done yet.
`docs/KNOWN-ISSUES.md` lists the problems we know of, and what to do about each.
`fmn COMMAND --help` describes each command.

## Report a bug

Open an issue at https://github.com/firmiana-lang/haskell-compiler/issues with the output of `fmn version`, the target (C,
WebAssembly or JavaScript), the smallest program that shows the problem, the command you ran and its whole output.

## Remove it

Delete the unpacked folder and `~/.firmiana`, and take the `export` line out of your shell's start file. Projects keep their
build files in `elm-stuff/`, which you can delete. What you wrote in `fmn playground` is in `~/firmiana-playground`.

## Licences

Firmiana: `LICENSE`. The software inside it: `THIRD-PARTY-NOTICES`.
