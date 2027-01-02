# Firmiana @VERSION@: public beta for Windows

Firmiana is a compiler (`fmn`) for a language with Elm's syntax that builds Elm 0.19 projects, and its own `.fmn` files, into
native programs (through C), WebAssembly and JavaScript.

[Elm](https://elm-lang.org) is a small functional language, made for web pages; you need not know it to start. This is a beta:
expect bugs, and expect some things to change.

## Requirements

- Windows 11 on x86-64 (Windows 10 is untested).
- For native programs, a C compiler: **llvm-mingw**, release 20261202, the UCRT build for x86-64. Download
  `llvm-mingw-20261202-ucrt-x86_64.zip` (190 MB, 700 MB unpacked) from
  https://github.com/mstorsjo/llvm-mingw/releases/tag/20261202 . Its SHA-256 is
  `@LLVM_MINGW_SHA256@`
  (`certutil -hashfile llvm-mingw-20261202-ucrt-x86_64.zip SHA256` prints yours). Other releases are untried.
- `fmn` looks for the C compiler in this order: `--cc=PROG`, the variable `FIRMIANA_CC`, the variable `CC`, the folder
  `share\firmiana\llvm-mingw` of Firmiana, and then `PATH`.
- Network access to https://package.elm-lang.org and https://github.com when a project first needs a package. Packages are kept
  in `%APPDATA%\firmiana` (`FIRMIANA_HOME` moves it). Elm's own package folder is never touched.
- Optional, for WebAssembly: wasi-sdk 34. Download `wasi-sdk-34.0-x86_64-windows.tar.gz` (620 MB) from
  https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34, unpack it, and set `WASI_SDK_PATH` to the unpacked folder (or
  put it at `share\firmiana\wasi-sdk` of Firmiana).
- Optional: node, only for `fmn repl` and to run JavaScript output yourself; git, only for packages from git repositories.

## Unpack and set the PATH

Open a Command Prompt in the folder that holds the download, and type:

```cmd
tar -xf firmiana-@VERSION@-windows-x86_64.zip
set "PATH=%CD%\firmiana-@VERSION@-windows-x86_64\bin;%PATH%"
fmn version
```

The last line prints the version (with its commit and date), then `based on Elm 0.19.3`. The `set` line holds for that window
only: to keep it, add the full path of the `bin` folder to `Path` in "Edit environment variables for your account". Keep the
folder's layout: `fmn` finds its files in `share\`, beside `bin\`.

## Install the C compiler

Put the llvm-mingw zip in the same folder, and type:

```cmd
tar -xf llvm-mingw-20261202-ucrt-x86_64.zip
move llvm-mingw-20261202-ucrt-x86_64 firmiana-@VERSION@-windows-x86_64\share\firmiana\llvm-mingw
```

## A first program

```cmd
mkdir hello
cd hello
fmn init
```

Answer `y`. This writes `elm.json` and a starter `src\Main.fmn`. Save the following as `src\Hello.fmn`:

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

```cmd
fmn make src\Hello.fmn --output=hello
hello
```

It prints `Hello from Firmiana!`. `fmn run src\Hello.fmn` does both steps and leaves no program behind. Add `--optimize` to
`make` for a fast production build.

The starter `src\Main.fmn` is a web page, not a command line program: `fmn make src\Main.fmn` writes `index.html`, which you open
in a browser.

## WebAssembly

With wasi-sdk unpacked and `WASI_SDK_PATH` set (see Requirements):

```cmd
copy "%WASI_SDK_PATH%\bin\clang.exe" "%WASI_SDK_PATH%\bin\clang"
fmn make src\Hello.fmn --output=hello.wasm
```

writes a WASI program; with [wasmtime](https://wasmtime.dev) installed, `wasmtime hello.wasm` prints `Hello from Firmiana!`. The
`copy` line is needed once: this beta's `fmn.exe` looks for a file named `clang`, without `.exe`. For a page,
`fmn make src\Main.fmn` gives an `index.html` with WebAssembly inside (without wasi-sdk it gives JavaScript, and says so).

## Desktop apps

A browser program can be built into one `.exe` that runs in its own window. In the folder of the first program:

```cmd
fmn make src\Main.fmn --output=MyApp.gui
fmn make src\Main.fmn --output=MyApp.gui --target=win64-wasm
```

Each line writes `MyApp.exe`: the first as native code, with llvm-mingw; the second with the program as WebAssembly, with
wasi-sdk (after the `copy` line above). On Windows use `--target=win64-wasm` for that form, not `--target=wasm`, which looks for
the Linux window host. The app needs Microsoft's WebView2 Runtime, which Windows 11 has. `docs\DESKTOP-APPS.md` says what
else there is to know, among it what to send along with an app.

## SmartScreen and Smart App Control

`fmn.exe` and the programs it builds are **not signed**.

- SmartScreen may show "Windows protected your PC" for a program you downloaded: click "More info", then "Run anyway". To
  clear the download mark from the whole kit, right-click the zip, open Properties and tick "Unblock" before you unpack it.
- Smart App Control (Windows 11), when it is on, blocks unsigned programs and offers no "Run anyway": that stops `fmn.exe` and
  the programs it builds. You can turn it off under Windows Security, "App & browser control"; find out first whether your
  Windows lets you turn it on again (older updates of Windows 11 need a reinstall for that).

## An Elm project you already have

Run `fmn make` on its entry file, as you would `elm make`. If `elm.json` says `"elm-version": "0.19.1"`, change it to `"0.19.3"`.
For `.elm` files the JavaScript is Elm 0.19.3's, except where Firmiana repairs a bug of Elm (guide, chapter 4).

## What Firmiana adds

In `.fmn` files: 64-bit `Int`, sized integers, `Vector`, functions attached to a type, command line programs with files and
standard input, calls into C, and lightweight processes (`Concurrent`), which native programs run on several threads (guide 8.6).
`fmn test` runs the tests of a project, and `fmn playground` opens an editor in your browser.

## What the Windows kit does not have

- There is no `fmn publish`.
- A `[glsl| ... |]` shader block is refused. Build such a program with the Linux or macOS `fmn`.

## The guide

`docs\guide\`, in this folder: start with `01-quickstart.md`; chapter 4 lists what differs from Elm and what is not done yet.
It was written for Linux: where it writes `./hello`, type `hello`, and use `set` where it uses `export`.
`docs\KNOWN-ISSUES.md` lists the problems we know of, and what to do about each. `fmn COMMAND --help` describes each command.

## Report a bug

Open an issue at https://github.com/firmiana-lang/haskell-compiler/issues with the output of `fmn version`, the target (native,
WebAssembly or JavaScript), the smallest program that shows the problem, the command you ran and its whole output.

## Remove it

Delete the unpacked folder and `%APPDATA%\firmiana`, and take the entry out of `Path`. Projects keep their build files in
`elm-stuff\`, which you can delete. What you wrote in `fmn playground` is in `firmiana-playground` in your user folder.

## Licences

Firmiana: `LICENSE`. The software inside it: `THIRD-PARTY-NOTICES`.
