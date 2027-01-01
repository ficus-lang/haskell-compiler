# FIX-FIELDS: field names that are not ASCII

`type alias P = { é : Int, ab : Int }` and `P 1 10` gave é = 10, ab = 1 in C and WebAssembly. A record's fields are in the order of Elm's
`Name` (`instance Ord` in AST.Prim.Name: the length in bytes, then the bytes): ab, é. Six places that have field names as Strings sorted by
`(length n, n)`, which counts characters: é, ab. With fields of different classes the C generator refused the program.

## The rule

`Firmiana.Mono.FieldOrder` (`nameOrder`, `sortFields`, `sortFieldsBy`) is the only place that has this order for Strings. It makes the String
a `Name` again and uses its `Ord`. Users: Spec.Expr (constructor of a record alias, full and partial), Spec.Types (`rowFieldsT`, `rowTypesT`),
RowShape (`substShape`), Eval (`MRecord`), CGen.Ports (encoder), PortDesc (decoder order, JSON shape), Spec.ElmOrder (module and value names).
Everywhere else fields come from `Map.toList` over `Name`, by position, or by `lookup`.

`compare` and `hash` of a derived member use another order on purpose: alphabetical, by code point (CGen.Helpers `alphabetical`).

t5: no change is needed. `length` of a String counts UTF-16 units there, but FieldOrder does not count; `Name`'s `compare` is
`compareFast` in both compilers (t5_text.c: bytes).

## C names

`Firmiana.Mono.CGen.CName`: a C name made from a name of the program is ASCII. With -std=c99 clang, so every WebAssembly build, refuses letters
above U+FFFF and some below (ꙋ, ᵃ) in an identifier; gcc refuses them with -pedantic. An ASCII name is unchanged (`v_x`); another local is
`vu_` with `_` as `__` and each other character as `_<hex>_`, so that two parameters never share a C name.

Not changed: `FMN_PORT_<port>` in `<Module>_ports.h` keeps the port's own letters, because host programs use the name. A host in clang
cannot include the header of a program with a port name that has a letter C99 does not allow.

## Port names

CGen.Entry wrote the names of the program's port table with Haskell's `show`, whose decimal escapes C reads as octal: a port with a name that
is not ASCII could not be subscribed to or sent to (`there is no incoming port`), and the runner printed a wrong name. They go through
`PortDesc.cString` now, as in the header.

## Test

Step `recabi`, `firmiana-tests/recabi/fieldnames.py`.
