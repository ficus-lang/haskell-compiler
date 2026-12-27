# NEST-1: updates of nested records without a copy

Branch `perf/nest1` from `perf/vec-rec` 94b408448, 27 December 2026. Rules: `Firmiana.Mono.NestRead`, called by `ReadOrder`.
Gate step `nestupd`.

## The cause

    { o | bag = add x o.bag, turns = o.turns + 1 }

`o.bag` is a record in a box. `add` consumes it: its fields get counts, but the box, alive as long as `o`, holds them too: two owners, a copy. `ReadOrder` left a field read alone; `LeafSplit` refuses `o` when a read has another class than the field.
Also `let _up = o` of an update and `MSeq o ..` of an update of every field kept `o` alive.

## The rules

1. (`FIRMIANA_NO_NESTREAD=1`: off) An operand consumes a place reached through a box: every use of the VARIABLE in the later operands moves in
   front. A path (`o.turns`) moves from anywhere, also out of a branch, and is read once for all its uses; other reads as in READ-ORDER: total
   and always evaluated.
2. (`FIRMIANA_NO_LETREAD=1`: off) The same across `let x = v in ..` and `case v of ..`, there also for READ-ORDER's own reads (`length v` after
   `let w = push x v`). `MSeq o b` is `b`.

If one use cannot move (the whole of `o`, a capture), nothing moves.

New in `ReadOrderCheck` (it shares no code with the rules): a path may be used several times and in branches; a match may not bind a name of the
read again; both programs are compared without second names and without `MSeq` of a path. New faults `oN`: a read in front of the binding of
its variable; an evaluation left out that does something.

## Results

`nestupd`: 21 shapes copy at most 20 times in 2,000 updates (was: each time), 5 that need the old value copy each time, in gcc, ASan+UBSan,
`FMN_DROP_ALL` and WASM; output as Elm.

Million instructions for 10,000, 20,000 and 40,000 pushes:

| | before | after |
|---|---|---|
| only3, both3 | 26, 91, 331 | 1.8, 3.3, 6.3 |
| two3 | 54, 183, 667 | 3.3, 6.3, 12.3 |
| hof | 29, 96, 342 | 4.6, 8.9, 17.6 |

lisp, calc, unify, parse_json, n-body: the same C. Own source: 511 moved reads (27 before), C -0.011%; its self-hosted compile +0.31%
(361.59 to 362.70 G instructions, the rules' own cost included).
`fbip`: three shapes that had to copy measure only the length of the old value, and no longer copy; new `-held` cases keep it.

**Strings stay quadratic** (str, stronly, dictstr): `t ++ "abcdefgh"` on a plain variable costs the same 324 M: `fmn_str_append` always
allocates. The cure is growth in place.

## Slice 3: Dict.update, and Array.get then Array.set (not built)

`Dict.update k f d` is `case f (get k d) of Just v -> insert k v d; Nothing -> remove k d`: the tree holds the element while `f` runs.

- **How**: one descent that owns the tree. A unique node gives its element away (a shared one: a count), `f` runs, the new value goes
  into the cell.
- **A crash in `f`** ends the program. **`Nothing`** needs `remove` from the root: a second descent.
- **Checkers**: nothing proves that the new body is `Dict.update`, and the constructors of `Dict` are private.
- **It is not enough.** `Maybe.map` and `\m -> case m of ..` borrow the `Maybe`, so the element is counted again under the `Just`. Measured with a
  copy of `Dict` (40,000 pushes, 2 keys): 192 M today, 191 with the descent, 191 with an owned `Maybe` (`FIRMIANA_BORROW_PROJ=1`), 16.6 with both.
- **Small values** (Int): +18% instructions with 2 keys, -2% with 1,000.
- **Array**: a take needs a walk that tests every node, and a `TakeCheck` for trees.

With the borrow inference this is over 200 lines. The borrow rule should come first.

## What to attack first

1. `ReadOrderCheck.oneName` and `evaluated` weaken the comparison: is each an identity of the language?
2. `NestRead.move`: a path out of a branch where its name is another variable; only `ReadOrderCheck.place` would notice.
3. References read early get a count that a branch may not need: a cost, never a wrong value.
