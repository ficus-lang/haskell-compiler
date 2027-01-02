# 1. Quickstart

Four commands make your first web page:

```
mkdir hello
cd hello
fmn init
fmn make src/Main.fmn
```

`fmn` is the Firmiana compiler: it turns your program into something a computer can run. The commands make a new folder,
start a project in it and build the page `index.html`. `fmn init` asks a question
first; answer `y`.

To follow along you need:

- Linux on a 64-bit PC (x86-64).
- `fmn` on your `PATH`, which is the list of folders where the shell looks for commands.
- A C compiler (gcc; clang and tcc work too), for **native programs**: programs that run directly on your computer,
  without a browser. Firmiana writes C code, and the C compiler turns it into the program.
- wasi-sdk 34.x, for **WebAssembly** (a compact program format that browsers and other tools can run). wasi-sdk is a set
  of tools that builds it from C.

`fmn --version` prints exactly `0.19.3` on standard output, as Elm does, so tools that parse Elm's version keep working; at a terminal a second line, on standard error, names Firmiana. `fmn version` prints the Firmiana version, for example `fmn 0.1.0-beta (1234abcd, 2027-01-02)` and `based on Elm 0.19.3`; include it in any report. The head of `fmn --help` shows it too.
The **package cache**, the folder where downloaded libraries are kept, is `~/.firmiana` (set `FIRMIANA_HOME` to move it); Elm's `~/.elm` is not touched. The first `init` or `make` needs the network to download packages.

## Start a project

```
mkdir hello
cd hello
fmn init
```

Answer `y`. You get three files:

- `elm.json`, which lists what the project uses (the file `elm init` writes);
- `src/Main.fmn`, your program: a counter. A `.fmn` file is Elm code, and may also use what Firmiana adds;
- `.gitignore`, which tells the git version control tool what to leave out.

`fmn init --package` starts a package (a library for others to use) instead.

An Elm application that you already have works too, if its `elm.json` says `"elm-version": "0.19.3"`. If it says `0.19.1`,
change that line by hand: `fmn`, like Elm 0.19.3, refuses another version.

## Make a web page

```
fmn make src/Main.fmn
```

Open `index.html` in a browser. For a `.fmn` program it holds WebAssembly when wasi-sdk is found, else JavaScript, and
`fmn` says so in a notice. `fmn make src/Main.fmn --output=main.html` gives JavaScript; for a plain Elm program
it is the same as Elm 0.19.3's, apart from fixes of Elm bugs (4.11).

With `--target=wasm` as well, `main.html` loads two more files, `main.mjs` and `main.wasm`, and a browser refuses that for
a page opened from disk: run `fmn reactor` in the folder and open `http://localhost:8000/main.html`
(`python3 -m http.server` in the folder serves it too).

## What `make` writes

For example, `fmn make src/Hello.fmn --output=hello` writes a program called `hello`. The name after `--output=` decides
what you get. Without `--output`:

- a command line program (one you use in a terminal; it uses `Cli.program` or `Cli.interact`, chapter 6): a native
  **executable** (a file you can run) named after the source file (`src/Main.fmn` gives `Main`), or `Main.wasm` with
  `--target=wasm`;
- any other `.fmn` file: `index.html`, WebAssembly if wasi-sdk is found, else JavaScript with a notice;
- a `.elm` file: `index.html` in JavaScript, as Elm (WebAssembly with `--target=wasm`);
- `--debug` and `--target=native` give the JavaScript `index.html` for a page program; several page entry files give
  `elm.js`.

With `--output`, the name decides:

| Name | What you get |
|---|---|
| `x.js`, `x.html` | JavaScript (`x.html --target=wasm` is a WebAssembly page) |
| a name without an extension | a native executable |
| `x.c` | C source code |
| `x.wasm` | a WASI command: a WebAssembly program that runs outside a browser |
| `x.mjs` | a WebAssembly module with its JavaScript |

## Make a native executable

Save this as `src/Hello.fmn`:

<!-- guide: q-hello/Hello.fmn -->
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

```
fmn make src/Hello.fmn --output=hello
./hello
```

This prints `Hello from Firmiana!`.

Browser programs run only in the browser. A native program writes its output through a port named `output`. A **port**
is Elm's way to send a value out of the program. Here `init` sends the text once, when the program starts.

An output name without an extension asks for an executable. Firmiana writes the C to
`elm-stuff/firmiana-native/hello.c` and compiles it.

This is a **development build**: it is made quickly, but the program runs several times slower than it could. When you want
speed, or give the program to somebody, make the **production build**:

```
fmn make src/Hello.fmn --optimize --output=hello
```

`--optimize` refuses programs that use `Debug`.

Which C compiler is used? A development build uses `$CC` (an environment variable that names a compiler) if it is set,
else `tcc`, `clang` or `gcc`, the first one it finds (`tcc` is by far the fastest compiler; a program that starts processes, chapter 8, or has C files of its
own, chapter 7, takes clang or gcc before `tcc`). A production build uses
`$CC`, else `cc`. Add `--cc=clang` to pick a different compiler, or `--debug` to build with `-O0 -g` (no optimisation,
with information for a debugger). `--output=hello.c` writes only the C, of the production build (with `--dev`, of the
development build).

## Run it

```
fmn run src/Hello.fmn
```

This builds a temporary executable (a development build; `fmn run --optimize` for production), runs it, deletes it and exits
with the program's **exit code** (the number a program hands back to say whether it succeeded). Build messages go to stderr,
the error output, so they do not mix with what your program prints.
A browser program is refused: build it with `fmn make` and open the page.

```
fmn run src/Hello.fmn -- one "two words"
```

Arguments after `--` go to the program as its flags (the values it gets when it starts), as a JSON list of strings, for a
`Program (List String) ...`. `Hello` has `()` flags, so it ignores them.

## WebAssembly

```
fmn make src/Hello.fmn --output=hello.wasm
wasmtime hello.wasm
```

The first line builds a WASI command. WASI is a standard that lets a WebAssembly program work outside a browser, and
`wasmtime` is a tool that runs such a program. The build needs wasi-sdk 34.x: in `WASI_SDK_PATH` when that is set, else in
`<bin>/../share/firmiana/wasi-sdk` (`<bin>` is the folder that holds `fmn`), else in `/opt/wasi-sdk`. Without it you get a
"NO WASI SDK" message; C and JavaScript output do not need it.

Instead of `wasmtime` you can use node (a program that runs JavaScript) with a script that uses `node:wasi`, such as
`firmiana-tools/wasm/run_wasi.mjs` in the compiler's repository. In your own script, start node with
`--no-turbo-fast-api-calls`: without it node (seen with 20.20 and 21.5) can crash with a segmentation fault (a bad memory
access) once the program uses more than about 32 MB of WebAssembly memory. This is a bug in node's WASI, not in your
program. `run_wasi.mjs` sets the flag itself; wasmtime does not need it.
