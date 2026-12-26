# Firmiana code style

Design note, branch `design/style`, 2 Dec 2026. Applies to `.fmn` and `.elm` sources: the overlay modules, the libraries, the T5
translation of the compiler, and the tests. Layout (indentation, blank lines, line breaks) belongs to `fmn format` and is not covered
here. Everything else follows Elm's style guide (https://elm-lang.org/docs/style-guide) unless a rule below says otherwise.

Each rule has a reason and a short example. The size limits are soft: break one when the result reads better, and say why in a comment.

## 1. Naming

**Elm conventions.** `camelCase` values, `PascalCase` types and constructors, module names as nouns (`Console`, `Vector`).
*Why:* Firmiana code should read as Elm code; readers come from Elm.

**Use names qualified.** Expose only types and operators by name; call functions through their module.
*Why:* in a large program the module prefix says where a name comes from (Elm's guide: "`Set.union` is always preferable to `union`").

```elm
-- good
import Dict exposing (Dict)
import Task exposing (Task)

lookup = Dict.get key table

-- bad
import Dict exposing (Dict, get, insert)

lookup = get key table
```

**Predicates `isX` / `hasX`, conversions `toX` / `fromX`, builders `withX`.** A builder takes a value and returns it with one setting
changed. *Why:* the name tells the reader the type of the result.

```elm
-- good
isTerminal : Stream -> Task x Bool
toList : Vector a -> List a
withTimeout : Float -> Request -> Request

-- bad
terminal : Stream -> Task x Bool
list : Vector a -> List a
timeout : Float -> Request -> Request
```

**No abbreviations, except `i`, `n`, `acc`, `msg`, `model`.** *Why:* a short name saves typing once and costs reading every time.

```elm
-- good
receiveWithin milliseconds mailbox = ...

-- bad
receiveWithin ms box = ...
```

## 2. Size (soft limits)

**A function up to about two screens, about 80 lines.** *Why:* a reader should be able to hold the whole function at once.

**A long `case` arm becomes a named function.** *Why:* the `case` then reads as a table of what happens, and each arm gets an
annotation and a name.

```elm
-- good
update msg model =
    case msg of
        Finished (Ok code) ->
            finishWith code model

        Finished (Err text) ->
            failWith text model

-- bad: forty lines of the error path inline under `Finished (Err text) ->`
```

**A module up to about 1,000 lines, counting comments and blank lines.** *Why:* past that a module usually holds two ideas; split it
along them. Section 8 names the one exception.

## 3. Types

**An annotation on every top-level value.** *Why:* the annotation is the documentation the compiler checks; constrained functions
need one anyway (guide 2.3).

```elm
-- good
total : List Money -> Money
total =
    List.foldl Money.add Money.zero

-- bad
total =
    List.foldl Money.add Money.zero
```

An `Iter` shows its state in the annotation (`Iter ( Int, Int ) a` after `take`, ITER-DESIGN 1.1). Write it anyway, or give the
state a type alias; the rule has no exception for pipelines.

**A custom type instead of a `Bool` parameter.** *Why:* `True` at a call site says nothing; a constructor says what it means.

```elm
-- good
type Wrap = Wrap | NoWrap
render : Wrap -> String -> String

-- bad
render : Bool -> String -> String
```

**Opaque types with smart constructors.** Expose the type without `(..)` and give functions that build only valid values.
*Why:* the invariant is checked in one place instead of at every use.

```elm
-- good
module Port exposing (Port, fromInt, toInt)

fromInt : Int -> Maybe Port

-- bad
module Port exposing (Port(..))   -- anyone can build Port -1
```

An exported type carries its members whether or not it is exposed with `(..)` (G70), so an opaque type still meets constraints in
other modules; see section 5.

**No partial functions.** Return `Maybe` or `Result`; never loop forever or crash on a bad input. *Why:* Elm programs do not crash,
and Firmiana keeps that. The library's own choice for out-of-range writes (`Vector.set` leaves the vector unchanged) is documented, not
copied: new functions return `Maybe` or `Result`.

```elm
-- good
head : List a -> Maybe a

-- bad
head : List a -> a
head list =
    case list of
        x :: _ -> x
        [] -> head list
```

**No `Debug` in committed code.** *Why:* `Debug.log` changes output that must equal Elm's byte for byte, and `Debug.todo` is a crash.
Tests that print with `Debug.log` (the guide examples) are the exception: there the output is what is tested.

## 4. Choosing the data structure

**`List` for small or sequential data, `Vector` for indexed or large data, `Iter` for pipelines.** *Why:* each is fast at one thing:
`List` at the front, `Vector` at an index (one bounds test and a load, guide 3.1), `Iter` at a chain of steps that fuses into one loop
(ITER-DESIGN section 3).

```elm
-- good
counts : Vector Int          -- indexed by bucket
pending : List Job           -- taken from the front
Iter.range 1 n |> Iter.map square |> Iter.foldl (+) 0

-- bad
counts : List Int            -- List.drop i to reach a bucket
List.range 1 n |> List.map square |> List.foldl (+) 0   -- two lists built and dropped
```

**Write vector updates so the vector is unique.** Pass the vector on and do not use the old name after the update; read what you need
first. The code is clean when `FMN_WARN_COPY=1` (and later the compiler's "this update copies" diagnostic) reports nothing.
*Why:* an update of a shared vector copies all of it (guide 3.3); one stray read makes a loop quadratic.

```elm
-- good
bump i n v =
    if i >= n then v else bump (i + 1) n (Vector.update i inc v)

-- bad: `v` is read after the update, so every update copies
bump i n v =
    let w = Vector.update i inc v in
    if Vector.length v < 0 then w else bump (i + 1) n w
```

`Array` stays the choice for code that must also build as Elm or run on JavaScript without the Firmiana JS extensions.

## 5. Attached functions

**Members and constraints only for real shared abstractions: equality, ordering, hashing, display.** Everything else is a plain function
of the module. *Why:* a constraint makes a function generic at a cost in reading and in compile time (one copy per type); it pays off
only when many types share the operation and generic code uses it.

```elm
-- good
sortBy : List a -> List a
    where
        a has compare : a -> a -> Order

-- bad: a member that no constraint will ever ask for
type Invoice = Invoice Data
    where
        printFooter : Invoice -> String
```

**Keep a type opaque when it has members.** Exporting the type exports its members too (G70), so hiding the constructors costs the
generic code nothing. *Why:* the invariant and the shared abstraction live in one module; importers get both without the constructors.

```elm
-- good: Money.fmn hides the constructor, its members still meet `sum`'s constraint
module Money exposing (Money, fromCents)

type Money
    = Money Int
    where
        zero : Money
        zero =
            Money 0

        add : Money -> Money -> Money
        add (Money a) (Money b) =
            Money (a + b)

-- Algebra.fmn
sum : List a -> a
    where
        a has zero : a
        a has add : a -> a -> a
sum values =
    List.foldl add zero values

-- Main.fmn
import Algebra
import Money exposing (Money)

total : List Money -> Money
total =
    Algebra.sum

-- bad: `exposing (Money(..))` only to make the members reachable; it lets importers build any Money
```

## 6. Effects and concurrency

**Effects at the edges.** Keep the program's logic in pure functions; `Task`s, `Console`, files and ports live in a thin outer layer
(`Cli.program`'s task, a worker's `update`). *Why:* pure code is tested by comparing values; effectful code needs a run.

```elm
-- good
run : Task Error Int
run =
    Console.readAll |> Task.andThen (\text -> Console.print (report (parse text))) |> Task.map (\_ -> 0)

-- bad: parse reads its own input line by line
parse : Task Error Table
```

**`Concurrent` for structure.** Use processes and mailboxes to separate independent activities (a reader, a worker, a timer), not to
gain speed on one thread (T1-D2: one scheduler thread). *Why:* the mailbox is the interface; each process stays a small sequential
program.

```elm
-- good: one process owns the log file and receives lines
Concurrent.spawnWith logger

-- bad: processes spawned per element of a computation that has no waiting in it
```

## 7. Comments, documentation, tests

**Comments say why, and cite the decision id when one exists.** *Why:* the code already says what; the reason is what a later reader
cannot recover.

```elm
-- good
-- stdout is flushed first so the two streams interleave as written (IO-D9)

-- bad
-- flush stdout then write to stderr
```

**A doc comment `{-| ... -}` on every exposed value.** *Why:* `elm make --docs` and editors show it where the value is used. A module
doc comment that lists the API does not replace them.

**A test for every exposed library function.** *Why:* the library is the base every program rests on, and its output must equal Elm's;
a function without a test is a function nobody has compared.

## 8. Translating Haskell (T5)

The T5 port turns the Haskell compiler into Firmiana. These rules keep the port reviewable against its source.

**Type classes become attached functions or functions of the type's module.** `Ord` on a type the port owns becomes its member `compare`;
`Eq` is `==`. A class over type constructors (`Functor`, `Applicative`, `Monad`, `Foldable`, `Traversable`; not planned in Firmiana) becomes
plain functions of the module that defines the type: `M.map`, `M.ok`, `M.andMap`, `M.chain`, `M.traverse`, where `M` is the module of the
monad's own type (`Parser`, `Annotation`, ...), or its `T5` library module for a type that Haskell's libraries define (`T5.Either`, `T5.State`). Code that is generic in the monad takes the functions it needs as leading
arguments. *Why:* the call says which monad it is in, the names are the same in every module, and a reviewer finds the instance where
Haskell has it.

```elm
-- good: `chain` of the module that defines the type
Parser.chain (\name -> Parser.map (Tuple.pair name) body) lower

-- good: generic in the monad, the functions are arguments
traversePair : ((b -> ( k, b )) -> fB -> fPair) -> (a -> fB) -> ( k, a ) -> fPair

-- bad: a module made for one instance (`ResultMonad.bind`), away from the type
```

**Monad stacks become `Result` and state-passing pipelines.** `ExceptT e (State s) a` becomes `s -> ( Result e a, s )`, chained with
small named helpers. *Why:* Firmiana has no do-notation and no higher-kinded types; an explicit state is visible to the reader and to the
uniqueness that lets vectors update in place.

```elm
-- good
step : State -> ( Result Error Value, State )

-- bad: a generic `Monad` record threaded through every function to imitate the Haskell stack
```

**`IO a` becomes `T5.IO.IO a`, an alias of `Task Error a`.** It runs on the main thread, one step after the other. The actions that ask the
system for something are in `Kernel.IO` and in one table (`firmiana-tools/t5/t5-io.tsv`); everything else about `IO` is ordinary Firmiana in `T5.IO`.
An action that is not in the table is not translated. *Why:* the table is the list of what the compiler needs from the system.

| Haskell | Firmiana | |
|---|---|---|
| `do x <- a; b` | `T5.IO.chain a <\| \x -> b` | `<-` with a pattern that can fail is not translated: write the `case` in the Haskell source |
| `let` in a `do` | `let` around the rest of the steps | evaluated when the steps in front of it have run, never before them |
| `when c a`, `unless c a` | `if c then a else T5.IO.ok ()` | `a` is not even built when it does not run |
| `forM_`, `mapM_`, `traverse_` | `T5.IO.forEach` | constant stack and memory |
| `forM`, `mapM`, `traverse` | `T5.IO.traverse` | the result list is the only thing that grows |
| `foldM`, `sequence`, `forever` | `T5.IO.foldl`, `T5.IO.sequence`, `T5.IO.forever` | |
| a function that calls itself as its last step | the same function | no loop helper: the call is the last thing its `chain` does |
| `throwIO e`, `ioError e`, `fail s` | `T5.IO.throwIO e`, `T5.IO.fail s` | a failing task |
| `exitWith`, `exitFailure`, `exitSuccess` | the same names in `T5.IO` | also a failing task, so `finally` and `bracket` run their cleanup |
| `catch`, `handle`, `try` at `IOException` | `T5.IO.catchIO`, `T5.IO.tryIO` | an exit passes through |
| `catch`, `handle`, `try` at `SomeException` | `T5.IO.catchAny`, `T5.IO.tryAny` | catches an exit too |
| `catch`, `try` at any other type | not translated | rewrite the Haskell source |
| `finally`, `onException`, `bracket`, `bracket_`, `bracketOnError` | the same names in `T5.IO` | when action and cleanup both fail, the cleanup's failure goes on |
| `evaluate x` | `T5.IO.ok x` | Firmiana has evaluated `x` already |
| `$(Crash.crashIO 'f) s`, `error s` | `T5.IO.crash`, `T5.Crash.error` | ends the program; nothing can catch it |
| `main :: IO ()` | `main : T5.IO.Program`, `T5.IO.program (...)` | exit code, and the text of an uncaught failure, as GHC |
| `setLocaleEncoding`, `hSetEncoding` | `T5.IO.ok ()` | text is UTF-8 always |

```elm
-- good: the failure is a value, the handler names what it catches
readOr : String -> FilePath -> T5.IO.IO String
readOr default path =
    T5.IO.catchIO (Kernel.IO.readText path) (\_ -> T5.IO.ok default)

-- bad: expects to catch a crash. `T5.Crash` is for faults of the compiler and ends the program
```

**A loop in `IO` ends in its own call.** The recursive call is the last step of the `chain`, with nothing after it: no `T5.IO.map` around it
and no `finally`. *Why:* then 1,000,000 rounds need no more stack or memory than one; a step that waits for the call is kept for each round.

**The type checker's store is a value.** `Type.*` works in `Check a`, a function from the store to the result and the new store
(`Type.Store.Persistent`); there is no mutable reference in the port. *Why:* Firmiana has none outside a kernel, and both stores give the same
output in Haskell.

**`where` becomes `let`.** *Why:* Elm has no `where` on functions; in Firmiana `where` means a type's members or a constraint block.

**Evan's module layout is kept.** One Firmiana module per Haskell module, same names and order of definitions, even when a module passes the
1,000 line limit. *Why:* a reviewer diffs the port against the Haskell file; moving code breaks that. Split a long module only after
the port is complete and verified.

## 9. Checks

A later lint, modelled on elm-review (one rule per check, configured per project, ignorable per file with a reason, each error with
its fix), can check these mechanically:

| check | rule |
|---|---|
| function longer than the limit (default 80 lines) | 2 |
| module longer than the limit (default 1,000 lines) | 2; ignored for T5 modules |
| top-level value without an annotation | 3 |
| `module M exposing (..)` or `import M exposing (..)` (a type's `T(..)` is allowed) | 1, 3 |
| an import that exposes a function by name | 1 |
| any use of `Debug` outside tests | 3 |
| exposed value without a doc comment | 7 |
| `Bool` parameter of an exposed function | 3 (warning only) |
| a vector update that copies | 4 (the compiler's diagnostic, not the lint) |

Left to review: names, abbreviations, which data structure, whether a member is a shared abstraction, where effects sit, whether a
comment says why, and test coverage.
