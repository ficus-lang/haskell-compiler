# 2. Functions attached to a type, and constrained type variables

<!-- guide: a-money/Main.fmn -->
```elm
type Money
    = Money Int
    where
        zero : Money
        zero =
            Money 0

        add : Money -> Money -> Money
        add (Money a) (Money b) =
            Money (a + b)

        toInt : Money -> Int
        toInt (Money a) =
            a
```

<!-- guide: a-money/Main.fmn -->
```elm
total : List Money -> Money
total =
    List.foldl Money.add Money.zero
```

<!-- guide-out: a-money -->
```text
total: 42
piped: 11
```

Here the type `Money` carries three functions of its own: `zero`, `add` and `toInt`. They are called its **members**.
You call them with the type name in front, as in `Money.add`. The two lines of output are `total` of
`[ Money 1, Money 2, Money 39 ]`, and `Money 5 |> Money.add (Money 6) |> Money.toInt`.

This chapter shows members, and then functions that work for any type that has the members they need. Such a function
says "my **type variable** `a` (the `a` in `List a`) must have a member `add` of this type". That is a **constraint**.

Everything is decided at **compile time** (when `fmn` builds the program, not when it runs). Every call is a direct call:
nothing is looked up while the program runs.

The syntax is new, so it only adds programs: no Elm 0.19 program changes meaning. It is accepted in `.fmn` files only
(Firmiana's own source files). A `.elm` file follows Elm 0.19.3 and gets Elm's own error with the hint "This is Firmiana
syntax; rename the file to .fmn". A program that uses the syntax is no longer valid Elm.

The examples print with `Debug.log`, which prints a label and a value. The `main` that calls `report` is the same in all
of them and left out here. Output lines are what a run prints on stdout (the normal output of a program).

## 2.1 Members: the `where` block of a type

The `where` block in the example above follows these rules:

- `where` comes after the last variant (the last choice of the custom type), on a later line, indented. The members are
  aligned under it. A member is an ordinary definition, with or without a **signature** (the line that gives its type, such
  as `zero : Money`). It can use the constructors of the type (`Money` is one).
- A member is called with the type name in front: `Money.add`, `Money.zero`. Currying (giving a function only some of
  its arguments), `|>` and `<<` work as for any function.

A member may have the same name as a top level function (one defined outside any block):

<!-- guide: a-two-types/Main.fmn -->
```elm
-- a top level function may have the name of a member
zero : Int
zero =
    7
```

<!-- guide-out: a-two-types -->
```text
Money.zero: Money 0
Count.zero: Count 101
zero: 7
```

Two types of one module may both have a member `zero`. The names live in different places, and `zero` alone still means
the top level one.

<!-- guide: a-inside/Main.fmn -->
```elm
        -- inside the block the members are visible by their plain names
        sum : List Money -> Money
        sum ms =
            List.foldl add zero ms
```

**Inside the `where` block** the members of that type are visible by their plain names (also recursively, so a member can
call itself), and there they win over a top level function of the same name. Outside the block write `Money.add`. A bare
`add` also works when no other name `add` is in scope (2.2).

A **type alias** (`type alias Meters = Float`) cannot have members:

<!-- guide-out: n-alias err -->
```text
A type alias is only another name for an existing type, so it cannot have
attached functions of its own. Two names for one type would have to share one
set of them.
```

Wrap the type in a custom type instead: `type Meters = Meters Float where ...`.

**How `P.f` is resolved**, that is, how the compiler decides what a name such as `Money.add` means. It tries in this order:

1. `P` is a module or an import alias (the name after `as`) that exposes `f`, exactly as in Elm.
2. `P` is a type declared in this module that has the member `f`.
3. `P` is an imported type in scope that has it, or the name is written `Alias.Type.f` or `Module.Type.f`.
4. Otherwise you get Elm's own "cannot find" error, except that for a type with members you get the list of its members
   (2.4).

A local type hides an imported one of the same name. Two imported types with one name that both have `f` give an
AMBIGUOUS NAME error that names both modules.

## 2.2 Modules: export and import

<!-- guide: a-export/Finance/Money.fmn -->
```elm
module Finance.Money exposing (Money(..), fromInt)
```

This line at the top of a module **exports** the type, its constructors **and its members**: other modules can use them.
`exposing (Money)` exports the type and its members, and hides only the constructors. Members cannot be exported one by
one.

An importer (a module that says `import`) reaches the members through the type name, or through the module name and the
type name:

<!-- guide: a-export/Main.fmn -->
```elm
import Finance.Money as Fm
import Finance.Money exposing (Money(..))
```

<!-- guide-out: a-export -->
```text
Money.add: Money 3
Fm.Money.add: Money 3
```

(The two lines are `Money.add (Money 1) (Money 2)` and `Fm.Money.add (Fm.fromInt 3) Money.zero`.)
`Finance.Money.add` would mean the function `add` of the module `Finance.Money`, not the member:
there is no shortcut for a module that is named like its type.

<!-- guide: a-import-type/Main.fmn -->
```elm
import Finance.Money exposing (Money, fromInt)
```

<!-- guide-out: a-import-type -->
```text
sum: Money 6
```

The members come with the type, so `exposing (Money)` on the import (no constructors) is enough to write `Money.add`.

**A type exported closed keeps its members.** "Closed" means exported without its constructors. Here the type is exported
as `Money`:

<!-- guide-out: a-closed -->
```text
total: Money 3
add: Money 3
```

(`total [ fromInt 1, fromInt 2 ]` and `Money.add (fromInt 1) (fromInt 2)`.) Importers cannot build a `Money` with a
constructor, but they can call `Money.add`: hiding the constructors does not hide the functions of the type.

**Bare names.** In the module of `Money`, outside the `where` block, this works:

<!-- guide: a-plain-name/Finance/Money.fmn -->
```elm
total : List Money -> Money
total =
    List.foldl add (Money 0)
```

<!-- guide-out: a-plain-name -->
```text
total: Money 3
```

Where Elm would say "I cannot find a variable `add`", a name that is a function attached to a type in scope is the
function of that type. The types at the use decide which one. A top level function, a local variable or an imported name
of the same spelling comes first, as in Elm. `Money.add` says the same; write it when the bare name could be unclear to
a reader.

Members also work across packages (libraries): the compiled interface of a module (its `.elmi` file) carries them. A
constrained function (next section) finds the members of a type wherever the type is known, whether its module exported
it with `(..)` or not.

## 2.3 Constraints: `where` after a signature

<!-- guide: c-sum/Main.fmn -->
```elm
sum : List a -> a
    where
        a has zero : a
        a has add : a -> a -> a
sum xs =
    List.foldl add zero xs
```

<!-- guide-out: c-sum -->
```text
money: Money 6
vectors: V2 4 6
empty: Money 0
```

The three lines are `sum` of three `Money`, of two `V2 Float Float`, and of an empty `List Money`.

Read the signature like this: "`sum` works for every type `a` that has a member `zero : a` and a member
`add : a -> a -> a`." Inside the body `add` and `zero` are plain names. Each use is checked against the type it is used
with. The compiler makes one copy of `sum` per type, and each copy calls that type's members directly, so there is no
cost while the program runs.

Rules:

- **The signature may be left out, or must be complete.** A function without a signature gets its `where` lines
  **inferred** (worked out by the compiler):

<!-- guide: e-no-signature/Main.fmn -->
```elm
total xs =
    sum xs
```

<!-- guide-out: e-no-signature -->
```text
r: T 1
```

`total` is used at `Money` like `sum` is. A signature that leaves out a `where` line it needs is an error (INCOMPLETE
TYPE ANNOTATION, 2.4). Write the signature of a function that others read.

- `has` is a keyword (a reserved word) only on these lines. Each line is `var has member : type`; the lines are aligned
  under `where`.
- The variable must occur in the signature's type. Members that take no arguments (`zero`) work.
- A function that calls a constrained function with its own type variable must repeat the constraints it needs:

<!-- guide: c-chain/Main.fmn -->
```elm
sumPlusZero : List a -> a
    where
        a has zero : a
        a has add : a -> a -> a
sumPlusZero xs =
    sum [ sum xs, zero ]
```

- **Name clashes and `as`.** A constraint may need a name that is taken:

<!-- guide: c-as/Main.fmn -->
```elm
twice : a -> a
    where
        a has add as plus : a -> a -> a
twice x =
    plus x x
```

<!-- guide-out: c-as -->
```text
twice: Money 42
add: 42
```

Elm does not allow **shadowing** (reusing a name that is already visible). So a constraint whose member name is already a
top level name (or two constraints with one name) must rename it with `as`. Above, the member `add` is called `plus`
inside `twice`. The type of the member is unchanged.

- A constrained function can live in another module or package. The constraint is part of its type in the
  interface (the example `c-modules` uses `Algebra.sum` on `Types.Money`).
- Elm's `number`, `comparable`, `appendable`, `compappend` are untouched and keep their Elm meaning.

## 2.4 Errors and their fixes

**NO ATTACHED FUNCTION.** Here `sum [ T 1 ]` is used, and `T` has only `mul` and `zero`:

<!-- guide-out: e-no-member err -->
```text
-- NO ATTACHED FUNCTION ------------------------------------------- src/Main.fmn

This `sum` call needs `T` to have an attached `add` function, but `T` has only
`mul` and `zero`.

26|     Debug.log "r" (sum [ T 1 ]) |> always ()
                       ^^^
Add it to the `where` block of `T`:

    add : T -> T -> T
```

The type has no attached function (member) of that name. The message names the ones it has and the line to add.
Fix: add the function to the `where` block of the type (and export the type if it lives in another module).

**ATTACHED FUNCTION MISMATCH** is the same with a function of the wrong type (here `T.plus : T -> Int -> T` where
`T -> T -> T` is needed):

<!-- guide-out: e-wrong-type err -->
```text
-- ATTACHED FUNCTION MISMATCH ------------------------------------- src/Main.fmn

This `sum` call needs the attached `plus` function with this type:

26|     Debug.log "r" (sum [ T 1 ]) |> always ()
                       ^^^
    T -> T -> T

But `T.plus` has this type:

    T -> Int -> T
```

The names of the operators (`add`, `sub`, `mul`, `compare`, ...) get their own title, OPERATOR FUNCTION WITH THE WRONG
TYPE, because `+` and `<` use them (2.5).

**INCOMPLETE TYPE ANNOTATION.** A function has a type annotation (its signature) and calls `sum` at its own type variable:

<!-- guide-out: e-missing err -->
```text
-- INCOMPLETE TYPE ANNOTATION ------------------------------------- src/Main.fmn

This `sum` call needs `a` to have attached `zero` and `add` functions:

14|     sum xs
        ^^^
But the type annotation of `total` does not say that `a` has them. Add these
lines under it:

    total : List a -> a
        where
            a has zero : a
            a has add : a -> a -> a

Or remove the type annotation: I can work out the `where` lines myself.
```

The signature does not say what `a` must have. Fix: copy the `where` lines it shows, or remove the signature.

**NAME CLASH.** The name of a `has` line is already a top level name:

<!-- guide-out: e-clash err -->
```text
-- NAME CLASH ----------------------------------------------------- src/Main.fmn

The line `a has add` gives the name `add`, but that is already the name of a
definition. The name is first defined here:

5| add a b =
   ^^^
And the `where` line is here:

11|         a has add : a -> a -> a
                  ^^^
Inside the definition the name could mean either one, so give the attached
function another name here with `as`:

    a has add as add_ : ...
```

A NAME CLASH is also the error for two attached functions of one type with one name ("The `T` type has multiple
attached `zero` functions").

Two other titles:

- ATTACHED FUNCTION WITHOUT TYPE ANNOTATION: a function that has to satisfy a `where` line inside its own module needs a
  signature.
- CYCLIC DEFINITION: two attached functions are defined by each other. It names them `T.a` and `T.b`, never the internal
  `T$$a`.

A name that does not exist, written as `Money.plus`, is Elm's NAMING ERROR with the list of the functions the type has:

<!-- guide-out: n-unknown-member err -->
```text
-- NAMING ERROR --------------------------------------------------- src/Main.fmn

I cannot find an attached function `Money.plus`:

18|     Debug.log "r" (Money.plus (Money 1) Money.zero) |> always ()
                       ^^^^^^^^^^
The `Money` type has these attached functions:

    Money.add
    Money.zero
```

**UNUSED VARIABLE IN WHERE.** A type variable of a `has` line is not in the signature's type:

<!-- guide-out: e-unused-var err -->
```text
-- UNUSED VARIABLE IN WHERE --------------------------------------- src/Main.fmn

The line `b has zero` mentions the type variable `b`, but nothing in the type of
`size` settles `b`:

14|         b has zero : b
            ^^^^^^^^^^
Each use of `size` settles its `where` lines by the types of its arguments and
its result (and a variable that has an attached function settles the types of
that function). Here no use of `size` could say what `b` is.

Use `b` in the type of `size` (an argument or the result), or remove the line.
```

No use could ever say which type `b` is. Fix: use `b` in the type of the function, or remove the line.

## 2.5 Operators, built-in types, `derive`, JavaScript, and what is not there

**Operators for your own types.**

<!-- guide: o-operator/Main.fmn -->
```elm
Debug.log "r" ( Money 1 + Money 2, Money 5 - Money 7, Money 3 * Money 4 )
```

<!-- guide-out: o-operator -->
```text
r: (Money 3,Money -2,Money 12)
```

A type that has the attached functions of `number` (`add`, `sub`, `mul`, `pow`, `neg`, `abs`, `fromInt`, `compare`, each
with its usual type) works with the number operators, as `Money` does above.

A type with only some of them (`Money` with just `add`) is a type error:

<!-- guide-out: n-operator err -->
```text
Addition does not work with this value:

14|     Debug.log "r" (Money 1 + Money 2) |> always ()
                       ^^^^^^^
This `Money` call produces:

    Money

But (+) only works with Int and Float values.
```

The message lists what is missing. Write `Money.add` for such a type, or add the missing functions. `==` keeps working on
any type without functions: it compares the two values part by part.

**Built-in types have attached functions too.** `sum [ 1, 2, 3 ]` with the `sum` of 2.3 works and gives `6`, because `Int`
and `Float` have `add` and `zero`:

<!-- guide-out: e-builtin -->
```text
r: 6
```

**`derive`.** You can ask the compiler to write some functions for you:

<!-- guide: n-derive/Main.fmn -->
```elm
type Suit
    = Hearts
    | Spades
    where
        derive compare, toString
```

<!-- guide-out: n-derive -->
```text
r: (LT,"Spades")
```

A line `derive compare, toString` in the `where` block generates those functions from the constructors. It works in C and
WASM (WebAssembly) output and is refused in JavaScript output (message DERIVED MEMBERS). The example compiles to C:
`fmn make src/Main.fmn --output=main` and run it, and it logs `r: (LT,"Spades")`.

A derived `compare` ignores a hand written `eq` (a member that says when two values are equal). A type with its own `eq`
must write `compare` itself.

**`where` on local definitions.** A definition inside a `let` cannot have a `where`:

<!-- guide-out: n-local err -->
```text
-- WHERE ON A LOCAL DEFINITION ------------------------------------ src/Main.fmn

The type annotation of `twice` is in a `let`, but I got stuck at this `where`:
```

Only top level functions and attached functions can have a `where` after the signature. The `where` lines of a `let`
definition are inferred, and writing them is an error.

**JavaScript output.** Constrained functions work in the JavaScript output too. The `sum` of 2.3 on `Money`, compiled to
JavaScript and run under node (a program that runs JavaScript), prints:

<!-- guide-out: e-js -->
```text
r: Money 1
```

`derive` is the exception (above). Members themselves (without constraints) are ordinary top level functions in the
JavaScript output.

Also not there: attached functions in the output of `fmn make --docs` (a doc comment on one is ignored), and exporting
single functions.

Not planned:

- method syntax `x.add(y)`;
- instances for types you do not own (saying, from outside, that someone else's type has `add`): wrap the type;
- higher-kinded constraints (constraints on a type that itself takes a type, such as `Functor`, `Monad`).

In the `.types` and `.mono` dumps (internal listings the compiler can write) an attached function shows as `Money$$add`.
Error messages never do.
