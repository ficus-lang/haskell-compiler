# 6. Command line programs: `interact`, tasks and the Elm architecture

The programs here are `.fmn` programs (`Cli` and `Console` are not importable from `.elm`), and run the same on C, on node
(`--output=x.js`, then `node x.js`) and, for the programs that do not read stdin, on WASM. Reading stdin is refused on WASM.

## 6.1 The shortest program: `Cli.interact`

`Cli.interact : (String -> String) -> Program` reads all of stdin, applies your function and writes the result to stdout, as Haskell's
`interact` does. There is no `Task`, no `Msg` and no exit code to think about. Stdin of this run is
`the quick brown fox` and `jumps over` on two lines.

<!-- guide-io: ioh-guide-1 Main.fmn -->
```elm
module Main exposing (main)

import Cli


main : Cli.Program
main =
    Cli.interact countWords


countWords : String -> String
countWords text =
    String.fromInt (List.length (String.words text)) ++ " words\n"
```

Output:

<!-- guide-io: ioh-guide-1 expected.out -->
```text
6 words
```

The function sees the text as it is (a `\r\n` stays), and the program writes exactly what the function returns. Empty input
gives the function `""`. Because all of stdin is read first, nothing is written before the end of input; at a terminal that
means after Ctrl-D.

For a program that answers as each line arrives (a terminal session, a pipe from a slow producer) use
`Cli.interactLines : (String -> String) -> Program`: the function gets one line without its `\n` (and a `\r` before it), and its
result is written with a newline and flushed at once. A last line without a newline is a line like the others, and its answer
gets the newline. Empty input writes nothing.

If stdin is not valid UTF-8 both programs write the error to stderr (`readAll: invalid UTF-8 at byte 4 (EILSEQ)`) and exit
with 1; `interactLines` has already written the lines before the bad one. If the reader of stdout goes away (`| head -1`) the
program ends quietly with exit code 141.

## 6.2 A pipeline of tasks, with one error type

When the program must ask, answer and go on, write a `Task`. Every operation of `Console` is a `Task Io.Error a` (or
`Task x a` when it cannot fail), and `Task.andThen` chains them from top to bottom with `|>`. `Io.Error` is the single error type of
all I/O; `Cli.program Io.errorToString run` runs the task, makes its result the exit code, and for a failure writes
`Io.errorToString` of the error to stderr and exits with 1.

`Console.prompt text` writes `text` with no newline, flushes, and reads one line. Stdin is `Ada`, `x`, `y`, one per line.

<!-- guide-io: ioh-guide-2 Main.fmn -->
```elm
module Main exposing (main)

import Cli
import Console
import Io
import Task exposing (Task)


main : Cli.Program
main =
    Cli.program Io.errorToString run


run : Task Io.Error Int
run =
    Console.prompt "Your name? "
        |> Task.andThen (\name -> Console.printLine ("Hello, " ++ name ++ "!"))
        |> Task.andThen (\_ -> Console.readAll)
        |> Task.andThen (\rest -> Console.printLine (String.fromInt (List.length (nonEmpty rest)) ++ " more lines"))
        |> Task.map (\_ -> 0)


nonEmpty : String -> List String
nonEmpty text =
    List.filter (\line -> line /= "") (String.lines text)
```

Output:

<!-- guide-io: ioh-guide-2 expected.out -->
```text
Your name? Hello, Ada!
2 more lines
```

`readAll` reads the rest of stdin, so the pipeline ends there. At the end of input `prompt` **fails** (kind `Io.Closed`, code
`EOF`) instead of answering `""`, so a program that asks again and again cannot spin forever on a closed stdin. With empty stdin the
same program prints the prompt and then fails (exit code 1):

<!-- guide-io: ioh-guide-2-eof expected.out -->
```text
Your name? 
```

Error text (stderr):

<!-- guide-io: ioh-guide-2-eof expected.err -->
```text
prompt: closed (EOF)
```

To handle it yourself, use `Task.onError` on the `prompt` (or `Console.readLine`, which gives `Nothing` at the end of input).

## 6.3 The Elm architecture with `Cli.program`

A program with state keeps the `Model` / `Msg` / `update` / `view` split of Elm. Each line of stdin is turned into a `Msg`, `update` is
a pure function, and a small `loop` task feeds one line at a time and prints `view`. The same functions would drive a
`Platform.worker` unchanged. Stdin is `5`, ` 7 `, `abc`, `-2` (no final newline).

<!-- guide-io: ioh-guide-3 Main.fmn -->
```elm
module Main exposing (main)

import Cli
import Console
import Io
import Task exposing (Task)


type alias Model =
    { total : Int, numbers : Int }


type Msg
    = Add Int
    | Skip String


init : Model
init =
    { total = 0, numbers = 0 }


update : Msg -> Model -> Model
update msg model =
    case msg of
        Add n ->
            { model | total = model.total + n, numbers = model.numbers + 1 }

        Skip _ ->
            model


view : Msg -> Model -> String
view msg model =
    case msg of
        Add n ->
            "+" ++ String.fromInt n ++ " -> total " ++ String.fromInt model.total

        Skip text ->
            "skipped " ++ text


toMsg : String -> Msg
toMsg line =
    case String.toInt (String.trim line) of
        Just n ->
            Add n

        Nothing ->
            Skip line


loop : Model -> Task Io.Error Model
loop model =
    Console.readLine
        |> Task.andThen
            (\line ->
                case line of
                    Nothing ->
                        Task.succeed model

                    Just text ->
                        let
                            msg =
                                toMsg text

                            next =
                                update msg model
                        in
                        Console.printLine (view msg next)
                            |> Task.andThen (\_ -> loop next)
            )


main : Cli.Program
main =
    Cli.program Io.errorToString
        (loop init
            |> Task.andThen
                (\model ->
                    Console.printLine (String.fromInt model.numbers ++ " numbers, total " ++ String.fromInt model.total)
                        |> Task.map (\_ -> 0)
                )
        )
```

Output:

<!-- guide-io: ioh-guide-3 expected.out -->
```text
+5 -> total 5
+7 -> total 12
skipped abc
+-2 -> total 10
3 numbers, total 10
```

`Cli.program` ends the program when `run` finishes, and its `Int` result is the exit code (here `0`). Use `Cli.exit n` inside the
task to end with another code from anywhere.

## 6.4 The same program on Windows

`fmn make src/Main.fmn --optimize --output=app --target=win64` builds `app.exe` for 64-bit Windows 10 or later. It is built on Linux, with the C
compiler of llvm-mingw (`--cc` or `FIRMIANA_CC` names it). Everything in this chapter works there, and `FileSystem` too, with the same results
and the same errors. Output lines end in `\n`, and the exit code is 141 when the reader of the output goes away. At a console the end of
input is Ctrl-Z and Enter at the start of a line.

What differs with files, because Windows has other rules:

- `/` and `\` both separate directories, and `A.txt` and `a.txt` are the same file.
- A name cannot contain `< > : " | ? *`, end in a dot or a space, or be a device name such as `CON` or `COM1`. To read such a file fails with
  `NotFound`, to make it with `InvalidArgument`. `NUL` is the null device.
- A file that another program has locked gives the error code `EBUSY` (kind `Other`).
- `..` is taken out of the path before Windows looks at it, so `missing/../a.txt` is `a.txt`.
- There are no permission bits: `metadata` gives the mode 0644, 0444 for a read-only file and 0755 for a directory.
