# REV-5: final soundness review before the freeze

integ/jan43 07e3d0da7, `bin/elmficINTEG43`, 1 January 2027; the two commits after it (4efd44e8b: Char literals in JavaScript) were read and are
right. Review only, nothing repaired. Programs: `firmiana-tests/final-review/` (`run.py`, `mixfuzz.py`).

## Verdict

**No, because of finding 1**: wrong output or a crash, without a message, for records with a field name that is not ASCII. It is old and the repair is
small (one order of fields). With it repaired I know no reason against the freeze: nothing in the December changes gave a wrong output, a leak, a race or
a refused program. Findings 2 and 3 can wait.

## Findings

1. **High, old (9 November, 01c345d5e).** A record constructor used as a function, and rows, sort fields by (length in *characters*, name); everything
   else uses the order of `Name` (length in *bytes*). `type alias P = { é : Int, ab : Int }`: `(P 1 2).é` is 2. With `{ é : List Int, ab : String }` a
   String is read as a List: crash (`findings/FieldNames.elm`). With `{ é : Float, ab : Int }`: "internal: no conversion from d to i". When the classes
   are equal no checker can see it; CHECK-FALLBACK does not help. JavaScript is right. Places: `Mono/Spec/Expr.hs:563, 619`, `Spec/Types.hs:181, 290`,
   `Eval.hs:168`; `CGen/Ports.hs:134` (order of JSON keys) was only read.
2. **Low, new (0778d316e).** `fmn_vdb_box_same` (`runtime/fmn_vdom_diff.h:252`) walks the box of the new argument with the shape of the old one. A
   polymorphic view is one clone for all records in a box, so `lazy view { inner = { x, y, z } }` and then `lazy view { inner = { x } }` with
   `view : a -> Html msg` reads past the smaller box (ASan, `findings/LazyShape.elm`, called from a C driver, not in a browser). Such a view cannot look
   inside, so the page stays right. Repair: compare the two shapes first.
3. **Low, old (9 November).** `==` on a record of 4000 parts or more is refused, as is `Vector.fromList` of such records (`findings/BigType.elm`: three
   aliases of 16 fields). Every use of an alias counts again; the message wrongly says that the type "grows without end". Places: `Spec/Keys.hs:222, 232`.
   A custom type around the record avoids it.

Also seen: gcc -O2 needs 84 s for a small random program with a record of more than 250 strings (clang 7 s).

## Answers

**1. Tables made before a change of the bodies.**
- *Captures*: computed again in each pass. Known updates them step by step (`FIRMIANA_CAPS_CHECK=1` compares; on for all fixed programs here). Rc uses one
  table across ReadOrder: `keepCaptured` keeps it right, ReadOrderCheck `lost` sees a loss.
- *Borrowed or owned*: inferred before ReadOrder (`Rc/Top.hs:49`). It is a contract; RcCheck checks the final bodies against it.
- *Arity, result classes, slots, `fmn_out`*: `gRets`, `gSlots`, `gOuts` are made from the final clones; `mpSlots` is made in Unbox and checked at the end.
- *Twins*: **not checked.** `CGen/Closures.hs:125-182` passes what the *original* captures to the twin, whose parameters are its own captures. Every pass
  after Twin treats both alike. In generated C the names agree for 15,519 twins (the self-hosted compiler of 31 December) and 47 (here): `twincaps.py`.
- *Known closures* (`Info`): made once; it only chooses what to specialize, and the parameters do not change in the pass.

**2. What no checker sees.** The order of record fields (finding 1); twin against original; the table of kernel signatures; the drops that `ClosureTail`
writes after `fmn_out`; the C of the runtime. A difference only gcc sees is still possible (a twin with another *number* of captures): I found no way to make
one, and the fallback would not catch it. Another *order* or name would be silent.

**3. Runtime.** Only finding 2. Wide objects: header sizes calculated for 256, 508 to 510, 763 and 764 references, and run with 250 to 300. Memory limits
of 20 MB to 1 GB with 0 to 16 workers and wide objects: 56 runs, each the right output or a message and exit 1, no hang. The FFI has no callbacks
into Firmiana; `fmn_stop` in the runtime's own event callbacks: only read. Without `-fno-strict-aliasing`: gcc -O3 and -flto, clang -O3 and -flto right in all runs (Wide without clang -flto); this is no proof.

**4. Together.** `Mix.fmn` (a record of 270 strings with vectors and closures, shared with 10 processes and sent to 5, updated, taken from and read in the
same functions): 6 builds, 0 to 16 workers, TSan, right. `mixfuzz.py`: 421 random programs of these shapes (a third with a record of 250 to 300 strings, half with
workers and TSan), 4427 runs: one failed, seed 318, which is finding 3. The generator then kept below 4000 parts.

## Runs

Fixed: Captured, Mix, Nan, Order, Results, Rows, Views, Wide; strict checks; ASan + UBSan, FMN_DROP_ALL, FMN_CHECK, gcc, clang, WebAssembly (not Mix),
`--no-rc`: all right, 0 objects live. About 20 small ones besides.

Not checked: threads on Windows and macOS, the browser for finding 2, Utf8 beyond its own gate, which I only read.

## For Fable

1. `compiler/src/Firmiana/Mono/CGen/Closures.hs:125-182`: captures of the original passed to its twin or worker; held by convention.
2. `compiler/src/Firmiana/Mono/CGen/ClosureTail.hs:184`: drops of borrowed arguments after the result is in `fmn_out`; no checker.
3. `compiler/src/Firmiana/Mono/Rc/Top.hs:49-57`: contracts and captures from before ReadOrder, used after it.
4. `runtime/fmn_stop.h:40`, `fmn_mt_exit.h:60`, `fmn_mt_work.h:345`: the end of the process while workers run, hold a lock or are being started.
5. `compiler/src/Firmiana/Mono/Spill.hs:19` and the cells in C: written by one struct type, read by another; only the flag covers it.
