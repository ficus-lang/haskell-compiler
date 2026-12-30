# Firmiana @VERSION@: private pre-release

Firmiana (`.fmn`) is an Elm-syntax language, back-compatible with Elm 0.19.x, that compiles to C and JavaScript (and WebAssembly).
This is a private test build. Please do not pass it on.

## Requirements

- Linux x86-64. `bin/fmn` is statically linked: it needs no shared libraries.
  Tested for command line programs, WebAssembly and JavaScript: Ubuntu 22.04, Debian 12, Fedora 45.
  Tested for desktop (`.gui`) apps: Fedora 45, Debian 13, Ubuntu 24.04 (Debian 12 and Ubuntu 22.04 are too old for them).
- A C compiler and the C library headers: gcc (Debian/Ubuntu: `gcc` and `libc6-dev`; Fedora: `gcc`), or clang or tcc
  (or name one with `--cc=PROG` or `CC=PROG`).
- `ca-certificates`: without it the package download fails.
- Network access to https://package.elm-lang.org and https://github.com the first time you start a project: the packages are
  cached in `~/.firmiana` (override with `FIRMIANA_HOME`). Elm's `~/.elm` is never touched.
- For WebAssembly only: wasi-sdk 34 (tested with 34.0). Download `wasi-sdk-34.0-x86_64-linux.tar.gz` from
  https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34, unpack it, and either set `WASI_SDK_PATH` to the unpacked
  directory or put it at `/opt/wasi-sdk` (or `<bin>/../share/firmiana/wasi-sdk`). When `WASI_SDK_PATH` is set, only it is used.
- For a native `.gui` desktop app (and to run it): glibc 2.38 or later, GTK 4.10 or later and WebKitGTK 6.0 (Debian/Ubuntu:
  `libwebkitgtk-6.0-4`; Fedora: `webkitgtk6.0`). Building one needs gcc or clang: `tcc` cannot link the GUI library.
  Details: `docs/TESTERS-GUI.md`.
- For Windows programs (`--target=win64`, built here and run on Windows): `llvm-mingw` 20261202, the UCRT build, from
  https://github.com/mstorsjo/llvm-mingw/releases/tag/20261202 . Unpack it and put its `bin/` on your `PATH` (or name the
  compiler with `--cc=PATH` or `FIRMIANA_CC=PATH`). See "Windows programs" below.
- node, only for `fmn repl` and for running JavaScript output yourself. `fmn reactor` needs no node.

The licences of what is inside the binary are in `THIRD-PARTY-NOTICES`.

## Quickstart (three steps)

```
export PATH=$PWD/bin:$PATH              # from the unpacked directory
mkdir hello && cd hello && fmn init   # answer y; writes elm.json, src/Main.fmn
fmn make src/Main.fmn                 # writes index.html: open it in a browser
```

`src/Main.fmn` is a browser program, so it runs in a page; `fmn run` is for command line and worker programs.
`fmn test` runs the tests in `tests/` (`fmn test --help`).
The full text is `docs/guide/01-quickstart.md`.

`fmn reactor` compiles `.elm` files only: it shows a `.fmn` file as source text. For `.fmn` use `fmn make`.

## What `fmn make` writes

Without `--output`:

| entry | output |
|---|---|
| a command line program (`Cli.program`, `Cli.interact`) | a native executable named after the file (`src/Main.fmn` gives `Main`); `Main.wasm` with `--target=wasm` |
| any other `.fmn` file | `index.html`: WebAssembly if wasi-sdk is found, else JavaScript, with a notice |
| a `.elm` file | `index.html`: JavaScript, as Elm writes it (WebAssembly with `--target=wasm`) |

`--debug` and `--target=native` give the JavaScript `index.html` for a page program. Several page entry files give `elm.js`.

With `--output`, the name decides: `x.js` and `x.html` are JavaScript (`x.html --target=wasm` is a WebAssembly page);
a name without an extension is a native executable (a development build: quick to make, slow to run; `--optimize` makes the
production build); `x.c` is C; `x.wasm` is a WASI command; `x.mjs` is a WebAssembly module
with its JavaScript.

`x.gui` is a desktop app: one executable that shows the page of a browser program in its own window
(`fmn make src/Main.fmn --output=x.gui`, `--id=NAME` to name its stored data). `--output=x.gui` builds **native** code by
default, with gcc or clang (not `tcc`), linked with the host; `--target=wasm --output=x.gui` gives the WebAssembly page
inside the generic host instead, which needs wasi-sdk to build. Either needs glibc 2.38 or later, GTK 4.10 or later and
WebKitGTK 6.0 to run; see `docs/TESTERS-GUI.md`.

A page can also be shown or packed without building a `.gui`:

    fmn make src/Main.fmn --target=wasm                # writes index.html
    fmn gui run index.html                             # a window on it (also --size WxH, --id NAME)
    fmn gui pack index.html -o MyApp                   # one executable; --id NAME names its stored data (default: from MyApp)

The compiler finds the GUI files in `share/firmiana/` beside its own `bin/` directory (`gui-host`, `gui-native/`,
`gui-host-services.txt`; for Windows apps `gui-host.exe` and `gui-native-win64/`): keep the unpacked layout.
`docs/TESTERS-GUI.md` has the details.

**Services of the GUI host as Tasks** (`.fmn` modules, projects that list `elm/json`). `Firmiana.Host.Dialog` has
`open : { title : String } -> Task Host.Error (Maybe String)` and `save : { title : String, name : String } -> Task Host.Error (Maybe String)`
(`Nothing`: the person cancelled), and `Firmiana.Host.File` has `read : String -> Task Host.Error String` (UTF-8 text) and
`write : String -> String -> Task Host.Error ()` (path, text); the host serves only files that the person picked in a dialog.
`Firmiana.Host.call`, `Firmiana.Host.toError` and `Firmiana.Host.errorToString` are the raw form. Without a GUI host (an ordinary browser, a native
program) every call fails with `NoHost`. A `.gui` app must list the services it uses in the `"gui"` settings, in `elm.json` (inside
`"firmiana"`) or `firmiana.json`:

    "firmiana": { "gui": { "allow": ["dialog.open", "file.read"] } }

The services are `dialog.open`, `dialog.save`, `file.read` and `file.write`. `fmn make --output=x.gui` collects the services that the
program can reach (its dependencies too) and stops with `GUI SERVICE NOT ALLOWED` when one is missing from `"allow"`; a name that the
program computes cannot be checked, so make prints a note naming the definition and goes on (a missing grant then shows at run time as
`NotAllowed`). A wrong shape of `"gui"` or an unknown service in `"allow"` stops make too. `"allow"` and `"ports"` are independent: neither
grants what the other lists. Other builds do not look at `"allow"`. In a native `.gui` the list is a declaration, not a barrier: the
program's own C can open any file.

## Windows programs

`fmn` runs on Linux only, but it can build programs for 64-bit Windows:

    fmn make src/Main.fmn --optimize --output=app --target=win64   # a command line or worker program: app.exe
    fmn make src/Main.fmn --output=app.gui --target=win64          # a desktop app, native code: app.exe
    fmn make src/Main.fmn --output=app.gui --target=win64-wasm     # a desktop app, the WebAssembly page (needs wasi-sdk too)

`FileSystem` works in them; chapter 6.4 lists what differs. A Windows desktop
app needs the Microsoft Edge WebView2 Runtime on the user's PC (Windows 11 has it); give `share/firmiana/WebView2-LICENSE.txt` to
your users with the `.exe`. Windows SmartScreen warns about programs that are not signed. The tests of `FileSystem` and of calling C
passed on real Windows 11 (the full-disk case was skipped); Windows 10 is untested. Desktop apps were tried separately on real
Windows 11 with the GUI host's own test kits. This is new: tell us what happens on your PC. More about desktop apps:
`docs/TESTERS-GUI.md`.

## What Firmiana adds to Elm

- 64 bit `Int`, UTF-8 strings with code point `Char`s, total division and powers (see chapter 4).
- Functions attached to a type (`where` blocks, constraints) and derived members (chapter 2).
- `Vector`, a flat array updated in place when unique (chapter 3), and sized integers (chapter 4).
- Native C output with reference counting (no tracing GC), plus WebAssembly (WASI) and JavaScript.
- Tests: `fmn test` runs the tests of a project as a native executable, or on WebAssembly with `--target=wasm`.
- Command line programs: `Cli.interact`, `Cli.program`, tasks, `FileSystem`, stdin and stdout (chapter 6).
- Windows programs, built on Linux: `--output=app --target=win64` writes `app.exe`. It needs llvm-mingw 20261202 (the ucrt archive; `fmn`
  says where to get it). `FileSystem` works in them; chapter 6.4 lists what differs. `fmn` itself does not run on Windows yet. The
  tests of `FileSystem` and of calling C passed on real Windows 11; Windows 10 is untested: reports are welcome.
- Concurrency: lightweight processes with typed mailboxes (`import Concurrent`), on one thread.
- Calling C (`extern`) from native, WASM and Windows programs: `docs/guide/07-calling-c.md` (new, open to change).

## What to expect

This is a preview. What was measured:

- **JavaScript** output behaves as Elm 0.19.3's, except where Elm's output has a bug that Firmiana repairs (chapter 4, 4.11).
  Apart from those repairs it is byte for byte what Elm writes.
- **The 100 most used packages:** 97 compile to C and 99 to WebAssembly (sweep of 6 December 2026).
- **Whole programs:** 16 third party and sample Elm applications (GraphicSVG, elm-ui, elm-css, elm-visualization,
  elm-markdown, syntax highlighting, elm-spa-example and two Elm compilers written in Elm), measured on 7 December 2026:

| | result |
|---|---|
| JavaScript identical to Elm's | 16 of 16 |
| builds to WebAssembly | 14 of 16 |
| builds to a native executable (C) | 13 of 16 |
| WebAssembly pages that behave as Elm's page (scripted run in a simulated DOM) | 13 of 13 that build |
| native programs with a static view that print Elm's page | 4 of 4 |

Since that measurement the repair of `Html.Keyed` (4.11) changes the JavaScript of programs that use keyed nodes, `elm-ui`
programs among them: they are no longer byte for byte Elm's.

Native builds of interactive browser programs were only built, since they have no page to run in; the two compilers
were only built.

The gaps, by cause:

- `elm-explorations/markdown` is a JavaScript library: JavaScript output only (elm-spa-example: no C, no WebAssembly).
  `dillonkearns/elm-markdown` is written in Elm and builds for every target.
- `elm/http` has no native client yet: no C output (one of the compilers; it builds to WebAssembly).
- A limit of the C and WebAssembly code generator: one generic function needed at more than 64 types is refused
  ("cannot specialize ... more than 64 instances"). The larger compiler stops here.

**Please try your own Elm projects**, on WebAssembly and native: copy the project, rename its `.elm` files to `.fmn`,
and run `fmn make` (add `--output=NAME` for native). The gaps you hit are the feedback we want most.

## Targets and limits to know

- Http and File on WASM need the browser host. A WASM command that uses Http exits with code 1 and a message saying so.
  Native C refuses both; use `FileSystem` there.
- The `elm-explorations/markdown` package works for JavaScript output only.
- `fmn version` prints the Firmiana version, commit and date (also the head of `fmn --help`). `fmn --version` prints
  exactly `0.19.3` on standard output on purpose, so tools that parse Elm's version keep working; at a terminal a second
  line, on standard error, names Firmiana.

## Known rejects

Firmiana rejects `elm-markup` 3.0.1. Elm 0.19.3 accepts that package only because of a type checker bug; Firmiana does not
copy the bug, so you get a type error there. Other differences from Elm are listed in chapter 4.

## Where to report problems

Send reports to the person who invited you. Please include:

- the output of `fmn version`,
- the target (C, WASM or JavaScript),
- the smallest program that shows the problem,
- the command you ran, and the whole output.

## Known limits

See `docs/guide/04-differences-from-elm.md` (chapter 4) for what differs from Elm and what is not done yet.
In short: `fmn test` is a first version (native C or WebAssembly; see `fmn test --help`); Http and the browser kernels have no native (C) output; some features are native only.

Preview 1 opening a project built by this preview prints one 'Corrupt File ... d.dat' message, rebuilds, and gives the same output; deleting elm-stuff avoids it.
