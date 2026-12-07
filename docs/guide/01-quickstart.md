# 1. Quickstart

You need `ficus` on your `PATH` and, for native programs, a C compiler (gcc, clang or tcc).
`ficus --version` prints exactly `0.19.3`, as Elm does, so tools that parse Elm's version keep working. `ficus version` prints the Ficus version, for example `ficus 0.1.0-dev (da64dfec, 2026-12-06)` and `based on Elm 0.19.3`; include it in any report. The head of `ficus --help` shows it too.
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
ficus make src/Main.fic --output=main.html
```

Open `main.html` in a browser. For a plain Elm program the JavaScript is the same as Elm 0.19.3's.

## Make a native executable

Browser programs run only in the browser. A native program writes its output through a port named `output`. Save this as
`src/Hello.fic`:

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
`elm-stuff/ficus-native/hello.c` and compiles it with `$CC` (default `cc`) at `-O2`. Add `--cc=clang` to pick a different
compiler, or `--debug` to build with `-O0 -g`. `--output=hello.c` writes only the C.

## Run it

```
ficus run src/Hello.fic
```

This builds a temporary executable, runs it, deletes it and exits with the program's exit code. Build messages go to stderr.
Arguments after `--` go to the program as its flags, as a JSON list of strings, for a `Program (List String) ...`:

```
ficus run src/Hello.fic -- one "two words"
```

`Hello` has `()` flags, so it ignores them.

## WebAssembly

`ficus make src/Main.fic --output=main.wasm` needs wasi-sdk 34.x. Set `WASI_SDK_PATH` to its directory. Without it you get a
"NO WASI SDK" message; C and JavaScript output do not need it.
