# Known issues

These are the problems we know of in the beta, with what to do about each. If you find another, please
[open an issue](https://github.com/firmiana-lang/haskell-compiler/issues). Intended differences from Elm are in
[chapter 4 of the guide](guide/04-differences-from-elm.md).

## On every output

- **An `elm.json` for 0.19.1 is refused** ("ELM VERSION MISMATCH"), as Elm 0.19.3 does. Change the line in an application to
  `"elm-version": "0.19.3"` by hand.
- **`mdgriffith/elm-markup` 3.0.1 does not build**, nor does a project that uses it. It has a type error that Elm misses
  ([its issue 51](https://github.com/mdgriffith/elm-markup/issues/51)). Use a corrected copy of the package.
- **There is no formatter for `.fmn` files.** elm-format and elm-review have not been tried on them.
- **A constructor with more than 255 arguments, in a module that another module imports**, makes a later build print
  "Corrupt File". A native or WebAssembly build still succeeds. A JavaScript build stops with "CORRUPT CACHE": delete
  `elm-stuff/` and build again. Elm 0.19.3 does the same.

## Native programs

- **A browser program built as a native program prints nothing** and ends without an error. Build its page with
  `fmn make src/Main.fmn`; `fmn run` tells you so.
- **`elm/http` and `elm/file` are refused.** Build a WebAssembly page or a desktop app (`--output=app.gui`). To read and write
  files in a native program, use `FileSystem`.
- **gcc is slow on very large records** with `--optimize`: two programs with a record of about 300 strings took 13 and 27
  seconds, with clang about half. Use `--cc=clang`, or a development build.
- **`fmn gui run` and `fmn gui pack` can stop on Linux with "failed to create OS thread"**, rarely, before anything has
  happened. Run the command again. `fmn make --output=NAME.gui` does not have this problem.

## WebAssembly

- **A page made with `--output=main.html --target=wasm` stays empty when opened from disk**: the browser refuses to load
  `main.mjs`. Run `fmn reactor` in the folder and open `http://localhost:8000/main.html` (`python3 -m http.server` there
  serves it too), or leave out `--output`: then `index.html` is one file that opens from disk.
- **Programs cannot read stdin**; the build stops with a message. Build a native program or JavaScript for node.
- **Deep recursion stops earlier.** Under wasmtime, a function that is not tail recursive stopped between 5,000 and 10,000
  calls ("call stack exhausted"); the same native program managed 100,000. Use a tail call, or give wasmtime more stack:
  `wasmtime -W max-wasm-stack=100000000 main.wasm`.
- **A page whose flags are `Json.Value` does not start without flags**, so the page that `fmn make` writes shows an error. In a
  copy of `main.html`, give `init` some flags: `init({ flags: {}, node: ... })`.

## Native programs and WebAssembly

JavaScript output does not have these problems.

- **`elm-explorations/markdown` and WebGL are refused.** For Markdown, `dillonkearns/elm-markdown` is written in Elm.
- **`main` cannot choose between browser programs** with `case` or `if`. Move the choice into `init`, `view` or `update`.
- **`==` on a record or custom type that holds NaN is `False`**, even for the same value; in Elm it can be `True`. Test with
  `isNaN`.
- **`Debug.log` in the arguments of a record alias constructor** prints in the order of the fields: for `Person (log 1) (log 2)`
  with the fields `name` and `age`, the age comes first. The value is right.
- **A record with more than about 4,000 parts cannot be compared with `==`**, counting the fields of the records inside it.
  The message wrongly says that its type "grows without end". Compare it in pieces.
- **Text or a `Vector` that grows inside a `Dict` through `Dict.update` is slow**, because each step copies it: 200,000 steps
  took 1.1 seconds, and 0.006 in the fast form of
  [chapter 5.5](guide/05-running-and-performance.md#55-what-is-fast-and-what-is-not).
- **A project folder with a letter outside ASCII, such as `é`, fails** where the locale is not UTF-8, as in many containers. Set
  `LANG=C.UTF-8`, and unset `LC_ALL`.
- **Every build compiles all modules again**, and lists modules such as `FmnOverlay` that are not yours. They are part of
  Firmiana.

## JavaScript

- **`derive` is refused.** Write the functions by hand, or build to another output.

## Windows and macOS

- **`fmn` and the programs it builds are not signed**, so the system may warn about them or stop them.
