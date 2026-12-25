# 1. Quickstart

You need Linux x86-64, `ficus` on your `PATH`, a C compiler (gcc; clang and tcc work too) for native programs, and
wasi-sdk 34.x for WebAssembly.
`ficus --version` prints exactly `0.19.3`, as Elm does, so tools that parse Elm's version keep working. `ficus version` prints the Ficus version, for example `ficus 0.1.0-dev (1234abcd, 2026-12-07)` and `based on Elm 0.19.3`; include it in any report. The head of `ficus --help` shows it too.
The package cache is `~/.ficus` (set `FICUS_HOME` to move it); Elm's `~/.elm` is not touched. The first `init` or `make` needs the network to download packages.

## Start a project

```
mkdir hello
cd hello
ficus init
```

Answer `y`. You get `elm.json` (the file `elm init` writes), `src/Main.fic` (a counter) and `.gitignore`.
`ficus init --package` starts a package instead.

## Make a web page

```
ficus make src/Main.fic
```

Open `index.html` in a browser. For a `.fic` program it holds WebAssembly when wasi-sdk is found, else JavaScript, and
`ficus` says so in a notice. `ficus make src/Main.fic --output=main.html` always gives JavaScript; for a plain Elm program
it is the same as Elm 0.19.3's.

## What `make` writes

Without `--output`:

- a command line program (`Cli.program`, `Cli.interact`, chapter 6): a native executable named after the file
  (`src/Main.fic` gives `Main`), or `Main.wasm` with `--target=wasm`;
- any other `.fic` file: `index.html`, WebAssembly if wasi-sdk is found, else JavaScript with a notice;
- a `.elm` file: `index.html` in JavaScript, as Elm (WebAssembly with `--target=wasm`);
- `--debug` and `--target=native` give the JavaScript `index.html` for a page program; several page entry files give
  `elm.js`.

With `--output`, the name decides: `x.js`, `x.html` (JavaScript; `x.html --target=wasm` is a WebAssembly page), a name
without an extension (native executable), `x.c` (C), `x.wasm` (WASI command), `x.mjs` (WebAssembly module with its
JavaScript).

## Make a native executable

Browser programs run only in the browser. A native program writes its output through a port named `output`. Save this as
`src/Hello.fic`:

<!-- guide: q-hello/Hello.fic -->
```elm
port module Hello exposing (main)


port output : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), output "Hello from Ficus!" )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
```

```
ficus make src/Hello.fic --output=hello
./hello
```

This prints `Hello from Ficus!`. An output name without an extension asks for an executable. Ficus writes the C to
`elm-stuff/ficus-native/hello.c` and compiles it.

This is a **development build**: it is made quickly, but the program runs several times slower than it could. When you want
speed, or give the program to somebody, make the production build:

```
ficus make src/Hello.fic --optimize --output=hello
```

`--optimize` refuses programs that use `Debug`. A development build uses `$CC` if it is set, else `tcc`, `clang` or `gcc`, the
first one it finds (`tcc` is by far the fastest compiler); a production build uses `$CC`, else `cc`. Add `--cc=clang` to pick a
different compiler, or `--debug` to build with `-O0 -g`. `--output=hello.c` writes only the C, of the production build (with
`--dev`, of the development build).

## Run it

```
ficus run src/Hello.fic
```

This builds a temporary executable (a development build; `ficus run --optimize` for production), runs it, deletes it and exits
with the program's exit code. Build messages go to stderr.
A browser program is refused: build it with `ficus make` and open the page.
Arguments after `--` go to the program as its flags, as a JSON list of strings, for a `Program (List String) ...`:

```
ficus run src/Hello.fic -- one "two words"
```

`Hello` has `()` flags, so it ignores them.

## WebAssembly

`ficus make src/Hello.fic --output=hello.wasm` builds a WASI command. It needs wasi-sdk 34.x: in `WASI_SDK_PATH` when that
is set, else in `<bin>/../share/ficus/wasi-sdk`, else in `/opt/wasi-sdk`. Without it you get a "NO WASI SDK" message; C and
JavaScript output do not need it.

Run it with `wasmtime hello.wasm`, or under node with a script that uses `node:wasi`, such as `ficus-tools/wasm/run_wasi.mjs` in the
compiler's repository. In your own script, start node with `--no-turbo-fast-api-calls`: without it node (seen with 20.20 and 21.5) can crash
with a segmentation fault once the program uses more than about 32 MB of WebAssembly memory. This is a bug in node's WASI, not in your
program. `run_wasi.mjs` sets the flag itself; wasmtime does not need it.
