# 8. Processes and messages

<!-- guide: t-first/Main.fmn -->
```elm
module Main exposing (main)

import Cli
import Concurrent exposing (Exit(..))
import Console
import Io
import Task exposing (Task)


-- the sum of the numbers from 1 to n, added to acc
sumTo : Int -> Int -> Int
sumTo n acc =
    if n == 0 then
        acc

    else
        sumTo (n - 1) (acc + n)


-- a task that does the sum when it runs
work : Int -> Task x Int
work n =
    Task.succeed ()
        |> Task.map (\_ -> sumTo n 0)


show : Exit Never Int -> String
show exit =
    case exit of
        Done total ->
            String.fromInt total

        Failed _ ->
            "failed"

        Killed ->
            "killed"


run : Task Io.Error Int
run =
    Concurrent.spawn (work 1000000)
        |> Task.andThen Concurrent.await
        |> Task.andThen (\exit -> Console.printLine (show exit))
        |> Task.map (\_ -> 0)


main : Cli.Program
main =
    Cli.program Io.errorToString run
```

Save this as `src/Main.fmn` in a new project (`fmn init`) and run it:

```sh
fmn run src/Main.fmn
```

It prints the sum of the numbers from 1 to 1000000:

<!-- guide-out: t-first -->
```text
500000500000
```

The sum was not worked out by `main` itself. `run` started a second **process** to do it, waited for that process to end,
and printed what it gave back. A process is a piece of work that goes on by itself, beside the rest of the program. In a
native program, processes can run at the same time on different processors.

Processes do not share variables. They send each other **messages**: values such as a number or a custom type. This chapter
shows how to start a process (**spawn** it), wait for its result (**await**), send and receive messages, send messages to
`update`, and stop a process (**kill** it).

`Concurrent` is a Firmiana module: `import Concurrent`, in `.fmn` files only. Every operation is a `Task`, a description of
work that runs when the program gets to it, chained with `Task.andThen` as in [6.2](06-command-line-programs.md#62-a-pipeline-of-tasks-with-one-error-type).
(Elm's own `Process` module stays as it is in Elm; `Concurrent` is a different one.)

## 8.1 Spawn and await

`Concurrent.spawn task` starts a process that runs `task`, and gives you a **pid** (a handle on the process).
`Concurrent.await pid` waits until the process has ended and gives its **exit value**, one of three:

- `Done a`: the task succeeded with `a`;
- `Failed err`: the task failed with `err`;
- `Killed`: somebody stopped the process (8.4).

You may await a process any number of times; once it has ended the answer is there at once.

**Put the work inside a function.** `work` above is `Task.succeed () |> Task.map (\_ -> sumTo n 0)`: the sum is inside the
function, so the new process does it. `Task.succeed (sumTo n 0)` would look much the same, but the sum would be worked out
first, by the process that calls `spawn`.

To have two pieces of work going at once, spawn both before you await either:

<!-- guide: t-two/Main.fmn -->
```elm
-- start both first, then wait for each: in a native program they run at the same time
run : Task Io.Error Int
run =
    Concurrent.spawn (work 1000000)
        |> Task.andThen
            (\first ->
                Concurrent.spawn (work 2000000)
                    |> Task.andThen
                        (\second ->
                            Task.map2 (\a b -> total a + total b)
                                (Concurrent.await first)
                                (Concurrent.await second)
                        )
            )
        |> Task.andThen (\sum -> Console.printLine (String.fromInt sum))
        |> Task.map (\_ -> 0)
```

<!-- guide-out: t-two -->
```text
2500001500000
```

In a native program on a machine with several processors the two sums are worked out at the same time.

## 8.2 Send and receive

<!-- guide: t-send/Main.fmn -->
```elm
type Command
    = Add Int
    | Say String
    | Stop


-- a process that keeps a running total: it takes one message, acts on it, and calls itself for the next
counter : Int -> Concurrent.Mailbox Command -> Task Io.Error Int
counter total box =
    Concurrent.receive box
        |> Task.andThen
            (\command ->
                case command of
                    Add n ->
                        counter (total + n) box

                    Say text ->
                        Console.printLine (text ++ " " ++ String.fromInt total)
                            |> Task.andThen (\_ -> counter total box)

                    Stop ->
                        Task.succeed total
            )
```

A process that wants messages is started with `Concurrent.spawnWith`. Its function gets a **mailbox**: the queue where its
messages arrive. `Concurrent.receive box` takes the oldest one, and waits if there is none. `counter` handles one message
and then calls itself for the next, so it keeps a running total without any variable that changes.

The other side needs the process's **address**, the right to send to it, which `Concurrent.address pid` gives:

<!-- guide: t-send/Main.fmn -->
```elm
run : Task Io.Error Int
run =
    Concurrent.spawnWith (counter 0)
        |> Task.andThen
            (\pid ->
                let
                    to =
                        Concurrent.address pid
                in
                Concurrent.send to (Add 1)
                    |> Task.andThen (\_ -> Concurrent.send to (Add 2))
                    |> Task.andThen (\_ -> Concurrent.send to (Say "so far"))
                    |> Task.andThen (\_ -> Concurrent.send to (Add 3))
                    |> Task.andThen (\_ -> Concurrent.send to Stop)
                    |> Task.andThen (\_ -> Concurrent.await pid)
            )
        |> Task.andThen
            (\exit ->
                case exit of
                    Done total ->
                        Console.printLine ("total " ++ String.fromInt total)

                    Failed error ->
                        Console.printLine (Io.errorToString error)

                    Killed ->
                        Console.printLine "killed"
            )
        |> Task.map (\_ -> 0)
```

<!-- guide-out: t-send -->
```text
so far 3
total 6
```

- `Concurrent.send to message` puts a message into the mailbox. It never waits. A message to a process that has ended is
  dropped, with no error.
- Only the process that owns a mailbox can receive from it.
- `Concurrent.receiveWithin 100 box` is `receive` that gives up after 100 milliseconds: it gives `Just message`, or
  `Nothing`.
- To get an answer, put your own address in the message. Inside the process, `Concurrent.self box` is its address.

## 8.3 Channels: messages for `update`

A program built the Elm way (a model, `update` and subscriptions) does not have a mailbox. Processes reach it through a
**channel**: an address whose messages arrive in `update`.

<!-- guide: t-channel/Main.fmn -->
```elm
update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Opened inbox ->
            ( { model | inbox = Just inbox }
            , Concurrent.spawn (sender (Concurrent.toAddress inbox))
                |> Task.perform (\_ -> Started)
            )

        Started ->
            ( model, Cmd.none )

        Got n ->
            let
                total =
                    Debug.log "total" (model.total + n)
            in
            ( { model | total = total }, Cmd.none )


subscriptions : Model -> Sub Msg
subscriptions model =
    case model.inbox of
        Just inbox ->
            Concurrent.listen inbox Got

        Nothing ->
            Sub.none
```

<!-- guide: t-channel/Main.fmn -->
```elm
-- what the process does: send three numbers, one after another
sender : Concurrent.Address Int -> Task x ()
sender to =
    Concurrent.send to 1
        |> Task.andThen (\_ -> Concurrent.send to 2)
        |> Task.andThen (\_ -> Concurrent.send to 3)
```

<!-- guide-out: t-channel -->
```text
total: 1
total: 3
total: 6
```

- `Concurrent.channel` makes a channel. Here `init` asks for one and it arrives in `update` as `Opened`.
- `Concurrent.listen channel Got` is a **subscription**: each message of the channel reaches `update` as `Got message`.
- `Concurrent.toAddress channel` is the address to give to the processes that will send.
- `Concurrent.sendCmd address value` sends from `update`, as a command.
- A message to a channel that nobody listens to is dropped. A message sent while `update` is just subscribing is kept.

`update` still handles one message at a time, so the model has only one writer.

## 8.4 Kill

<!-- guide: t-kill/Main.fmn -->
```elm
-- the process would sleep for an hour; it is stopped instead
run : Task Io.Error Int
run =
    Concurrent.spawn (Process.sleep 3600000)
        |> Task.andThen
            (\pid ->
                Concurrent.kill pid
                    |> Task.andThen (\_ -> Concurrent.await pid)
            )
        |> Task.andThen (\exit -> Console.printLine (show exit))
        |> Task.map (\_ -> 0)
```

<!-- guide-out: t-kill -->
```text
killed
```

`Concurrent.kill pid` stops a process, and `await` then gives `Killed`. `kill` itself does not wait.

A process can only be stopped between two steps of its task: at a `receive`, a `sleep`, an `await`, or between one
`andThen` and the next. **A long computation is not interrupted.** A process busy computing finishes that piece of work
first. If that was all it had to do, it ends normally, and `await` gives `Done`, not `Killed`.

## 8.5 What order is guaranteed

<!-- guide: t-send/Main.fmn -->
```elm
                Concurrent.send to (Add 1)
                    |> Task.andThen (\_ -> Concurrent.send to (Add 2))
```

Here `Add 1` arrives before `Add 2`. What you can rely on:

- **Messages from one sender to one address arrive in the order they were sent.** This holds for mailboxes and channels.
- **A message that a process sent before it ended is there before your `await` of that process gives its result.**

What you cannot rely on:

- The order of messages from **different** senders.
- The order of work in different processes, including what they print with `Debug.log` or `Console`. If the order of the
  output matters, send the results to one process and print from there.
- The moment a new process starts. With several threads it can start at once; with one thread it starts when the current
  one waits or ends.

## 8.6 How many threads

```sh
FMN_WORKERS=0 ./main
```

This runs a native program's processes on one thread.

- **Native programs** (C, built with gcc or clang) use several threads: by default one **worker** thread for each processor
  but one. `main` and `update` run on the first thread. `FMN_WORKERS=n` in the environment sets the number of workers.
- **JavaScript, WebAssembly and programs built with `tcc`** have one thread. `fmn` says so in a note when it builds
  such a program. Two computations cannot run at the same time there. A program gives the same results there as with
  several threads if it awaits the processes whose work it needs (8.7) and does not depend on an order that 8.5 leaves
  open.
- A development build of a program that uses `Concurrent.spawn` picks clang or gcc before `tcc`, so it has threads too.

A process is given a thread when it first runs and stays on it. On one thread, processes take turns: one runs until it has
to wait or ends. So a long computation makes the others on its thread wait.

## 8.7 Things to know

- **Await the processes whose work you need.** When the main task of a `Cli` program ends, the program ends. A process
  that is still working on another thread is stopped there and then, and its work is lost; on one thread it may still
  finish. Do not rely on either.
- **A process that waits for ever does not keep the program alive.** If every process is waiting for a message that nobody
  will send, the program simply ends, with exit code 0 and no message. So if some output is missing, look for an `await`
  or a `receive` that never gets its answer.
- **A crash ends the whole program.** `Debug.todo` in any process stops all of them, with exit code 1.
- A module of your own called `Concurrent` wins over this one.
