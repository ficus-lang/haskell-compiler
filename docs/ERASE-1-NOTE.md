# ERASE-1: one-constructor types without a box (C output)

Branch `feat/erase1`, from `feat/t5-pparser` 05f0c011.

A type with exactly one constructor of one argument is held as that argument; `FICUS_NO_ERASE=1` turns it off. JavaScript is unchanged.

**Where.** In the specializer, where a type gets its class (`Spec.Types.classOfT`, `classOfM`). `Ficus.Mono.Erase` decides once per program from all type definitions and records the field's type in `UnionShape`. The class of `T a` is then the class of the field, as for a type alias. Constructors and patterns disappear while the specializer walks the body, so every later pass sees ordinary code. Later is too late (classes are in keys and layouts); before type checking the constructor's name and members would be lost.

| Point | Rule |
|---|---|
| Types that contain only themselves | The field type is followed through erased types and parameters. A type that reaches itself this way stays boxed (`Never`, `type A = A B` with `type B = B A`). `T (Maybe T)` is erased. |
| Parameters | The decision is made per definition, never per use. `Id a` has the class of `a`; a struct is boxed where a variable holds it, as today. |
| Field classes | Counts, reuse and threads follow the field's class: none for a scalar, one for a reference, one per reference of a struct. |
| `==`, `compare`, `hash` | A written member of `T` first, else the field's own comparison. Hash values stay the same. |
| `Debug` | Uses the exact type, so it prints the constructor. |
| Patterns | `C p` becomes `p`, at any depth. `C` as a function is `\x -> x`. |
| Extern handles | Not implemented yet; they will have no constructor. An `extern` still refuses an erased type, as any custom type. |
| Rc checker, fault tests | No change: fewer objects to check. |
| `as` on a struct in a boxed slot | Keeps the struct's class (`fitPat`; record patterns had the same fault before). |

**Types that C code knows**

| Type | Choice |
|---|---|
| `Elm.JsArray.JsArray` and the other built-in types | boxed: runtime objects |
| `Time.Posix` | boxed: `Time.now` calls its constructor in C and stores a reference |
| Command and subscription types of effect managers (`Task`, `Random`, `Concurrent`) | boxed: a leaf must hold a reference |
| A field that is an extensible record | boxed: its layout depends on the row |
| `Bytes.Decode.Decoder` | erased; the kernels `wrap` and `unwrap` become nothing |
| `Set` | erased; the generated `Set.fromList` text reads the `Dict` directly |
| `Browser.Dom.Error`, `Cli.Msg`, `Random.Generator`, elm/parser, elm/url, elm-explorations/test | erased: only Elm code opens them |
| Ports and flags | no custom type can cross |

**One visible difference.** `T nan == T nan` on one object: True in Elm dev (identity), False with `--optimize` and here, as for Ficus records.

**Tests.** Gate step `erase1`: a case per row and random programs, against Elm. With the switch the C of 316 compiles equals `elmficPPARSE1`'s.

**Results** (instructions, `.text`, allocations; `FICUS_NO_ERASE=1` against on). Suite and benchmarks: no such types, C unchanged. Small parser: -23%, -16%, -26%. Translated parser, per round: parser -23%, interfaces -38%, canonicalize -22%, allocations -26%, `.text` -9%. `parse` (elm/parser): -7% instructions, +10% code (Known now copies the smaller combinators).
