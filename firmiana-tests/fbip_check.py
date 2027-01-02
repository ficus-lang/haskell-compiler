#!/usr/bin/env python3
"""FBIP checks (STAGE4-PLAN S6, docs/STAGE4-S6.md): the counters of small update loops.

  python3 firmiana-tests/fbip_check.py --elm bin/elmficNN --elm-home H --safe tools/safe [--only a,b] [--out DIR]

Each check is a small program compiled with `--rc` and built with -DFMN_STATS (gcc -O2). Its counters (allocations, array updates in
place and copied, partial applications taken apart, peak of live objects) must satisfy the bounds given with the check, and it must end
with 0 live objects. The bounds say what "in place" means for the loop: an `Array.set` loop on an array that nobody else holds
allocates nothing per update and copies nothing; a loop that keeps the old array copies every time. The bounds of `push` and of
`Dict.insert` record what is NOT in place yet (see the S6 note): a later improvement lowers them here. Exit status 1 on any failure."""
import argparse, os, re, shutil, subprocess, sys, tempfile
from crashes import crashed      # INTEG-40B: two equal crashes are not "the same"

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
STATS = re.compile(r"FMN_STATS: allocs (\d+) live (\d+) peak (\d+) dup (\d+) drop (\d+) free_slow \d+ reuse_hit (\d+) reuse_miss (\d+) inplace (\d+) copied (\d+) pap_steal (\d+)(?: clo_steal (\d+))?(?: vec_copy (\d+))?")

HEAD = '''module Main exposing (main)

import Array exposing (Array)
import Dict exposing (Dict)
import Vector exposing (Vector)


%s


main : Program () () ()
main =
    Platform.worker
        { init =
            \\_ ->
                let
                    _ =
                        Debug.log "result" (%s)
                in
                ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
'''

FILL = '''fill : Int -> Int -> Array Int -> Array Int
fill i n a =
    if i >= n then
        a

    else
        fill (i + 1) n (Array.set (modBy (Array.length a) (i * 7)) i a)
'''

VFILL = '''fill : Int -> Int -> Vector Int -> Vector Int
fill i n v =
    if i >= n then
        v

    else
        fill (i + 1) n (Vector.set (modBy (Vector.length v) (i * 7)) i v)


grow : Int -> Int -> Vector Int -> Vector Int
grow i n v =
    if i >= n then
        v

    else
        grow (i + 1) n (Vector.push i v)


sumV : Int -> Int -> Vector Int -> Int
sumV i acc v =
    case Vector.get i v of
        Just x ->
            sumV (i + 1) (acc + x) v

        Nothing ->
            acc
'''

TABLE = '''table : Int -> Dict Int (List Int) -> Dict Int (List Int)
table i d =
    if i <= 0 then
        d

    else
        table (i - 1) (Dict.insert (i - 1) [ i ] d)
'''

N = 100000
# name, declarations, expression, expected output of Debug.log, bounds (a function of the counters; the text is printed)
CHECKS = [
    ("set-tail", FILL, "Array.foldl (+) 0 (fill 0 %d (Array.repeat 20 0))" % N, None,
     "allocs <= 40 and copied == 0 and inplace >= %d" % N),
    ("set-one-level", FILL, "Array.foldl (+) 0 (fill 0 %d (Array.repeat 700 0))" % N, None,
     "allocs <= 120 and copied == 0 and inplace >= %d" % (2 * N * 0.9)),
    ("set-three-levels", FILL, "Array.foldl (+) 0 (fill 0 %d (Array.initialize 40000 identity))" % N, None,
     "allocs <= 4200 and copied == 0 and inplace >= %d" % (3 * N)),
    ("set-strings", '''fill : Int -> Int -> Array String -> Array String
fill i n a =
    if i >= n then
        a

    else
        fill (i + 1) n (Array.set (modBy (Array.length a) (i * 7)) (String.fromInt i) a)
''', "Array.foldl (\\s n -> n + String.length s) 0 (fill 0 %d (Array.initialize 1100 String.fromInt))" % N, None,
     "allocs <= %d + 1300 and copied == 0" % N),
    ("set-shared", '''keep : Int -> Int -> Array Int -> Int -> Int
keep i n a acc =
    if i >= n then
        acc

    else
        let
            b =
                Array.set (modBy 20 i) i a
        in
        keep (i + 1) n b (acc + Array.length a)
''', "keep 0 1000 (Array.repeat 20 0) 0", "20000", "copied == 0 and inplace == 1000"),       # NEST-1: only the length of the old value is read later, and it is read before the update; the -held case keeps the old value
    ("set-held", '''keep : Int -> Int -> Array Int -> Array Int -> Int -> Int
keep i n a old acc =
    if i >= n then
        acc

    else
        let
            b =
                Array.set (modBy 20 i) i a
        in
        keep (i + 1) n b a (acc + Array.length old)
''', "keep 0 1000 (Array.repeat 20 0) Array.empty 0", "19980", "copied == 1000 and inplace == 0"),
    ("set-global", FILL + '''

table : Array Int
table =
    Array.repeat 20 5
''', "( Array.foldl (+) 0 (fill 0 1000 table), Array.foldl (+) 0 table )", None, "copied == 1 and inplace == 999"),
    ("push", '''grow : Int -> Int -> Array Int -> Array Int
grow i n a =
    if i >= n then
        a

    else
        grow (i + 1) n (Array.push i a)
''', "Array.length (grow 0 %d Array.empty)" % N, str(N),
     "allocs <= %d and copied <= %d" % (N * 1.1, N * 1.05)),       # NOT in place yet: Array.push holds its tail twice (one copy of at most 32 words per push)
    ("pap", FILL.replace("fill", "unused") + '''

put : Array Int -> Int -> Int -> Array Int
put a i v =
    Array.set i v a


bind : (Array Int -> Int -> Int -> Array Int) -> Array Int -> (Int -> Int -> Array Int)
bind g a =
    g a


once : Int -> (Int -> Int -> Array Int) -> Array Int
once i f =
    f (modBy 20 i) i


loop : Int -> Int -> Array Int -> Array Int
loop i n a =
    if i >= n then
        a

    else
        loop (i + 1) n (once i (bind put a))
''', "Array.foldl (+) 0 (loop 0 %d (Array.repeat 20 0))" % N, None,
     "pap_steal == %d and copied == 0 and allocs <= %d + 40" % (N, N)),     # one partial application object per round
    # S7 part 3 (Firmiana.Mono.Twin): a closure object that nobody else holds gives its captured values to the call that consumes it
    ("clo-lambda", FILL.replace("fill", "unused") + """

put : Array Int -> (Int -> Int -> Array Int)
put a =
    \\i v -> Array.set i v a


once : Int -> (Int -> Int -> Array Int) -> Array Int
once i f =
    f (modBy 20 i) i


loop : Int -> Int -> Array Int -> Array Int
loop i n a =
    if i >= n then
        a

    else
        loop (i + 1) n (once i (put a))
""", "Array.foldl (+) 0 (loop 0 %d (Array.repeat 20 0))" % N, None,
     "clo_steal == %d and copied == 0 and inplace == %d and allocs <= %d + 40" % (N, N, N)),     # one closure object per round, the array is never copied
    ("clo-known-pap", FILL.replace("fill", "unused") + """

put : Array Int -> Int -> Int -> Array Int
put a i v =
    Array.set i v a


once : Int -> (Int -> Int -> Array Int) -> Array Int
once i f =
    f (modBy 20 i) i


loop : Int -> Int -> Array Int -> Array Int
loop i n a =
    if i >= n then
        a

    else
        loop (i + 1) n (once i (put a))
""", "Array.foldl (+) 0 (loop 0 %d (Array.repeat 20 0))" % N, None,
     "clo_steal + pap_steal == %d and copied == 0 and inplace == %d and allocs <= %d + 40" % (N, N, N)),     # a partial application of a known function
    ("clo-thunks", """type Stream
    = Stream Int (List Int) (() -> Stream)


from : Int -> List Int -> Stream
from n seen =
    Stream n seen (\\() -> from (n + 1) (n :: List.take 3 seen))


walk : Int -> Int -> Stream -> Int
walk k acc s =
    case s of
        Stream h seen rest ->
            if k <= 0 then
                acc + List.sum seen

            else
                walk (k - 1) (acc + h) (rest ())
""", "walk %d 0 (from (List.length [ 0 ] - 1) [])" % N, str(N * (N - 1) // 2 + (N - 1) + (N - 2) + (N - 3) + (N - 4)),
     "clo_steal == %d and peak <= 40" % N),       # every thunk is called once, by its only holder; INTEG-12: the start is not a constant (`from 0 []` is closed, total and cheap: LIFT-const makes it a global value, whose first thunk is shared and not stolen: clo_steal N - 1)
    ("clo-thunks-const", """type Stream
    = Stream Int (List Int) (() -> Stream)


from : Int -> List Int -> Stream
from n seen =
    Stream n seen (\\() -> from (n + 1) (n :: List.take 3 seen))


walk : Int -> Int -> Stream -> Int
walk k acc s =
    case s of
        Stream h seen rest ->
            if k <= 0 then
                acc + List.sum seen

            else
                walk (k - 1) (acc + h) (rest ())
""", "walk %d 0 (from 0 [])" % N, str(N * (N - 1) // 2 + (N - 1) + (N - 2) + (N - 3) + (N - 4)),
     "clo_steal == %d" % (N - 1)),       # the original variant: `from 0 []` is closed, total and cheap, so LIFT-const makes it a global value (INTEG-13); its first thunk is shared, not stolen: N - 1 steals. Compare clo-thunks, whose start is not a constant (N)
    ("clo-shared", FILL.replace("fill", "unused") + """

put : Array Int -> (Int -> Int -> Array Int)
put a =
    \\i v -> Array.set i v a


loop : Int -> Int -> Array Int -> Array Int
loop i n a =
    if i >= n then
        a

    else
        let
            f =
                put a
        in
        loop (i + 1) n (if Array.length (f 0 i) > 0 then f 1 i else a)
""", "Array.foldl (+) 0 (loop 0 %d (Array.repeat 20 0))" % (N // 100), str(N // 100 - 1),
     "copied >= %d and clo_steal <= %d" % (N // 100, N // 100)),     # a closure called twice: the first call must not take the array
    # V1 (docs/STAGE4-V1.md): the flat Vector. `vec_copy` counts the updates that copied a SHARED vector (the diagnostic of decision D3);
    # `copied` also counts the moves of a growing unique vector (about log2 n of them)
    ("vec-set", VFILL, "sumV 0 0 (fill 0 %d (grow 0 1000 (Vector.withCapacity 1000)))" % N, None,
     "allocs <= 4 and copied == 0 and vec_copy == 0 and inplace == %d + 1000" % N),
    ("vec-set-shared", VFILL + '''

keep : Int -> Int -> Vector Int -> Int -> Int
keep i n v acc =
    if i >= n then
        acc

    else
        let
            w =
                Vector.set (modBy 20 i) i v
        in
        keep (i + 1) n w (acc + Vector.length v)
''', "keep 0 1000 (grow 0 20 Vector.empty) 0", "20000", "vec_copy == 0 and inplace >= 1000"),
    ("vec-set-held", VFILL + '''

keep : Int -> Int -> Vector Int -> Vector Int -> Int -> Int
keep i n v old acc =
    if i >= n then
        acc

    else
        let
            w =
                Vector.set (modBy 20 i) i v
        in
        keep (i + 1) n w v (acc + Vector.length old)
''', "keep 0 1000 (grow 0 20 Vector.empty) Vector.empty 0", "19980", "vec_copy == 1000 and copied >= 1000"),
    ("vec-set-global", VFILL + '''

table : Vector Int
table =
    grow 0 20 Vector.empty
''', "( sumV 0 0 (fill 0 1000 table), sumV 0 0 table )", None, "vec_copy == 1 and inplace >= 999"),
    ("vec-push", VFILL, "Vector.length (grow 0 %d Vector.empty)" % N, str(N),
     "allocs <= 24 and vec_copy == 0 and copied <= 20 and inplace >= %d - 20" % N),       # amortized: 16 moves for 100,000 pushes
    ("vec-swap", VFILL + '''

rev : Int -> Int -> Vector Int -> Vector Int
rev i j v =
    if i >= j then
        v

    else
        rev (i + 1) (j - 1) (Vector.swap i j v)


many : Int -> Vector Int -> Vector Int
many k v =
    if k <= 0 then
        v

    else
        many (k - 1) (rev 0 (Vector.length v - 1) v)
''', "sumV 0 0 (many 200 (grow 0 1000 Vector.empty))", None, "vec_copy == 0 and inplace >= %d" % N),
    ("vec-update-strings", '''bump : Int -> Int -> Vector String -> Vector String
bump i n v =
    if i >= n then
        v

    else
        bump (i + 1) n (Vector.update (modBy (Vector.length v) (i * 7)) (\\s -> String.fromInt (String.length s + i)) v)
''', "String.length (String.concat (Vector.toList (bump 0 %d (Vector.fromList (List.map String.fromInt (List.range 1 100))))))" % N, None,
     "vec_copy == 0 and copied == 0 and inplace == %d and peak <= 420" % N),
    ("vec-update-records", '''type alias R =
    { name : String, n : Int, tags : List Int }


bump : Int -> Int -> Vector R -> Vector R
bump i n v =
    if i >= n then
        v

    else
        bump (i + 1) n (Vector.update (modBy (Vector.length v) (i * 7)) (\\r -> { r | n = r.n + i }) v)
''', "List.sum (List.map .n (Vector.toList (bump 0 %d (Vector.fromList (List.map (\\i -> R (String.fromInt i) i [ i ]) (List.range 1 100))))))" % N, None,
     "vec_copy == 0 and copied == 0 and inplace == %d and peak <= 620 and allocs <= 1000" % N),       # the element is taken out, changed and put back: the vector is never copied
    ("vec-of-vectors", VFILL + '''

rows : Int -> Vector (Vector Int) -> Vector (Vector Int)
rows k vv =
    if k <= 0 then
        vv

    else
        rows (k - 1) (Vector.push (grow 0 50 Vector.empty) vv)


poke : Int -> Int -> Vector (Vector Int) -> Vector (Vector Int)
poke i n vv =
    if i >= n then
        vv

    else
        poke (i + 1) n (Vector.update (modBy 40 i) (Vector.set (modBy 50 (i * 3)) i) vv)
''', "List.sum (List.map (sumV 0 0) (Vector.toList (poke 0 %d (rows 40 Vector.empty))))" % N, None,
     "vec_copy == 0 and inplace >= %d * 2 and allocs <= %d + 400" % (N, N)),       # the inner vector is unique while it is out of the outer one; one closure (the partial application of Vector.set) per round
    # V2: the functions written in Elm on the primitives build their result by `push` into a vector with room, so they allocate the result only
    ("vec-initialize", "", "Vector.length (Vector.initialize %d (\\i -> i * 2))" % N, str(N), "allocs <= 10 and vec_copy == 0 and copied == 0 and inplace >= %d" % N),
    ("vec-repeat-fold", "", "( Vector.foldl (+) 0 (Vector.indexedMap (\\i x -> i + x) (Vector.repeat %d 1)), Vector.foldr (\\x acc -> x + acc) 0 (Vector.repeat 10 2) )" % N,
     "(5000050000,20)", "allocs <= 20 and vec_copy == 0 and copied == 0 and inplace >= %d" % N),
    ("vec-map-rounds", VFILL + '''

rounds : Int -> Vector Int -> Vector Int
rounds k v =
    if k <= 0 then
        v

    else
        rounds (k - 1) (Vector.map (\\x -> x + 1) v)
''', "sumV 0 0 (rounds 100 (grow 0 1000 Vector.empty))", "599500", "allocs <= 140 and vec_copy == 0 and copied <= 12 and inplace >= 100 * 1000"),       # one new vector per map, never a copy
    ("vec-filter", VFILL, "Vector.length (Vector.filter (\\x -> modBy 3 x == 0) (grow 0 %d Vector.empty))" % N, "33334", "allocs <= 60 and vec_copy == 0 and inplace >= %d" % N),
    # growth of a unique vector by realloc: N pushes allocate only the pooled sizes and the first malloc'd block (copying doubling: 17 allocations)
    ("vec-push-grow", VFILL, "Vector.length (grow 0 %d Vector.empty)" % N, str(N), "allocs <= 8 and vec_copy == 0 and inplace >= %d" % (N - 30)),
    ("vec-append-loop", VFILL + '''

app : Int -> Int -> Vector Int -> Vector Int
app i n v =
    if i >= n then
        v

    else
        app (i + 1) n (Vector.append v (Vector.singleton i))
''', "Vector.length (app 0 %d Vector.empty)" % 20000, "20000", "vec_copy == 0 and inplace >= 20000"),       # the singletons are the allocations
    # V4 step 4 (docs/STAGE4-FIX1.md): `Vector.slice` consumes its vector; a unique one is cut in place (the capacity stays), a shared one is copied
    ("vec-slice-window", '''slide : Int -> Int -> Vector Int -> Vector Int
slide i n v =
    if i >= n then
        v

    else
        slide (i + 1) n (Vector.push i (Vector.slice 1 (Vector.length v) v))
''', "Vector.foldl (+) 0 (slide 0 %d (Vector.repeat 100 0))" % N, str(sum(range(N - 100, N))), "allocs <= 20 and vec_copy == 0 and copied == 0 and inplace >= 2 * %d" % N),       # a queue: drop the front, push at the back, never a copy
    ("vec-slice-shared", '''cut : Int -> Int -> Vector Int -> Int -> Int
cut i n v acc =
    if i >= n then
        acc

    else
        let
            w =
                Vector.slice 1 20 v
        in
        cut (i + 1) n v (acc + Vector.length w)
''', "cut 0 1000 (Vector.repeat 20 0) 0", "19000", "allocs >= 1000 and peak <= 12 and copied == 0"),       # v is used again: the slice gets a count first and copies
    ("vec-update-kept", '''keep : Int -> Int -> Vector Int -> Int -> Int
keep i n v acc =
    if i >= n then
        acc

    else
        let
            w =
                Vector.update (modBy 20 i) (\\x -> x + i) v
        in
        keep (i + 1) n w (acc + Vector.length v)
''', "keep 0 1000 (Vector.repeat 20 0) 0", "20000", "vec_copy == 0 and inplace >= 1000"),
    ("vec-update-held", '''keep : Int -> Int -> Vector Int -> Vector Int -> Int -> Int
keep i n v old acc =
    if i >= n then
        acc

    else
        let
            w =
                Vector.update (modBy 20 i) (\\x -> x + i) v
        in
        keep (i + 1) n w v (acc + Vector.length old)
''', "keep 0 1000 (Vector.repeat 20 0) Vector.empty 0", "19980", "vec_copy == 1000 and copied >= 1000"),       # the old vector is used again: every update copies
    ("vec-update-unique", '''bump : Int -> Int -> Vector Int -> Vector Int
bump i n v =
    if i >= n then
        v

    else
        bump (i + 1) n (Vector.update (modBy (Vector.length v) (i * 7)) (\\x -> x + i) v)
''', "Vector.foldl (+) 0 (bump 0 %d (Vector.repeat 100 0))" % N, "4999950000", "allocs <= 20 and vec_copy == 0 and copied == 0 and inplace >= %d" % N),
    ("vec-literal", '''lit : Int -> Int -> Int -> Int
lit i n acc =
    if i >= n then
        acc

    else
        lit (i + 1) n (acc + Vector.length (Vector.fromList [ i, i + 1, i * 2 ]) + Vector.foldl (+) 0 (Vector.fromList [ i, 1 ]))
''', "lit 0 %d 0" % N, "%d" % (N * 3 + (N * (N - 1) // 2) + N),
     "allocs <= %d + 10 and vec_copy == 0 and copied == 0" % (N * 2)),       # D6: two vectors per round and no list cells (the list would give four more objects each)
    ("dict-insert", '''fill : Int -> Int -> Dict Int Int -> Dict Int Int
fill i n d =
    if i >= n then
        d

    else
        fill (i + 1) n (Dict.insert (modBy 1000 (i * 7919)) i d)
''', "Dict.size (fill 0 %d Dict.empty)" % N, "1000",
     "peak <= 1010 and allocs <= %d" % (N * 12)),       # NOT allocation free: `balance` builds a node per level (the cell freed by insertHelp is not passed on)
    ("dict-insert-shared", '''fill : Int -> Int -> Dict Int Int -> Int -> Int
fill i n d acc =
    if i >= n then
        acc

    else
        fill (i + 1) n (Dict.insert (modBy 50 i) i d) (acc + Dict.size d)
''', "fill 0 2000 Dict.empty 0", None, "peak <= 200"),
    # PERF-borrow (Firmiana.Mono.BorrowPath): a lookup lends its dictionary, whatever the type of the values: at most one count per lookup
    # (the value found); before the rule 3 per node on the way. The functions that rebuild on the path they recurse on keep their reuse:
    # the counters of the three path-*-reuse checks are those of the compiler before the rule
    ("path-get", TABLE + '''

gets : Int -> Int -> Dict Int (List Int) -> Int
gets i acc d =
    if i <= 0 then
        acc

    else
        case Dict.get (modBy 2000 i) d of
            Just v ->
                gets (i - 1) (acc + List.length v) d

            Nothing ->
                gets (i - 1) acc d
''', "gets %d 0 (table 1000 Dict.empty)" % N, str(N // 2), "dup <= %d + 9000" % N),
    ("path-member", TABLE + '''

members : Int -> Int -> Dict Int (List Int) -> Int
members i acc d =
    if i <= 0 then
        acc

    else if Dict.member (modBy 2000 i) d then
        members (i - 1) (acc + 1) d

    else
        members (i - 1) acc d
''', "members %d 0 (table 1000 Dict.empty)" % N, str(N // 2), "dup <= %d + 9000" % N),
    ("path-insert-reuse", TABLE, "Dict.size (table %d Dict.empty)" % N, str(N), "allocs <= 2584000 and dup <= 900000"),
    ("path-map-reuse", '''bump : List (List Int) -> List (List Int)
bump xss =
    case xss of
        [] ->
            []

        xs :: rest ->
            (0 :: xs) :: bump rest


rounds : Int -> List (List Int) -> List (List Int)
rounds k xss =
    if k <= 0 then
        xss

    else
        rounds (k - 1) (bump xss)
''', "List.length (rounds 100 (List.map List.singleton (List.range 1 1000)))", "1000", "reuse_hit == 100000 and reuse_miss == 0 and allocs <= 103001"),
    ("path-filter-reuse", '''keep : Int -> List (List Int) -> List (List Int)
keep k xss =
    case xss of
        [] ->
            []

        xs :: rest ->
            if List.sum xs == k then
                keep k rest

            else
                xs :: keep k rest


rounds : Int -> List (List Int) -> List (List Int)
rounds k xss =
    if k <= 0 then
        xss

    else
        rounds (k - 1) (keep k xss)
''', "List.length (rounds 100 (List.map List.singleton (List.range 1 1000)))", "900", "reuse_hit == 94950 and reuse_miss == 0 and allocs <= 3001"),
    # REUSE-2 2c. reuse-yield: `form` is shared, so its token is empty; it must not take `Ok v` from the `Just` that `find` has just built
    # (before: 200000 allocations more, no hit). reuse-views: every caller of `tag` passes a part of a tree that it only borrows, so `tag`
    # borrows too (before: a count per call); `walk` and `tag` have no volatile load for a pattern that builds no cell, `flip` has them
    ("reuse-yield", '''type Form
    = Sym Int
    | Lit Int


find : Int -> Int -> Maybe Int
find k i =
    if i > 3 then
        Nothing

    else if k == i then
        Just (k * 10)

    else
        find k (i + 1)


eval : Form -> Result String Int
eval form =
    case form of
        Sym k ->
            case find k 0 of
                Just v ->
                    Ok v

                Nothing ->
                    eval (Lit -1)

        Lit n ->
            if n > 100 then
                eval (Sym (n - 100))

            else
                Ok n


sum : List Form -> Int -> Int
sum forms acc =
    case forms of
        form :: rest ->
            case eval form of
                Ok n ->
                    sum rest (acc + n)

                Err _ ->
                    sum rest acc

        [] ->
            acc


rounds : Int -> List Form -> Int -> Int
rounds k forms acc =
    if k <= 0 then
        acc

    else
        rounds (k - 1) forms (sum forms acc)
''', "rounds 100 (List.map (\\i -> Sym (modBy 4 i)) (List.range 1 2000)) 0", "3000000", "reuse_hit >= 200000 and allocs <= 210000"),
    ("reuse-views", '''type Tree
    = Leaf Int
    | Node Tree Tree


type Tag
    = Val Int
    | None


build : Int -> Tree
build n =
    if n <= 0 then
        Leaf 1

    else
        Node (build (n - 1)) (build (n - 1))


tag : Tree -> Tag
tag t =
    case t of
        Leaf n ->
            if n > 5 then
                None

            else
                Val (n + 1)

        Node a _ ->
            tag a


walk : Tree -> Int
walk t =
    case t of
        Leaf n ->
            n

        Node l r ->
            case tag l of
                Val n ->
                    n + walk l + walk r

                None ->
                    walk l + walk r


flip : Tree -> Tree
flip t =
    case t of
        Leaf n ->
            Leaf (n + 0)

        Node l r ->
            Node r (flip l)


rounds : Int -> Tree -> Int -> Int
rounds k t acc =
    if k <= 0 then
        acc

    else
        rounds (k - 1) t (acc + walk t)
''', "rounds 100 (flip (build 10)) 0", str(100 * (1024 + 2 * 1023)), "dup <= 2000 and 'volatile' not in fn('walk') + fn('tag') and 'volatile' in fn('flip')"),
    # the tail calls of a recursive group stay tail calls (a caller that must drop something after the call would need stack for each
    # step, and keep the objects: the peak). tail-calls: `x` is a view in a new `Just`; tail-yield: the only cell that `c` could give
    # yields to the `Just` of `find`
    ("reuse-tail-calls", '''type Cell
    = Cell Int Int


ping : Int -> Vector Cell -> Cell -> Cell
ping n v c =
    case c of
        Cell a b ->
            if n <= 0 then
                Cell b (a + 1)

            else
                case Vector.get (modBy 3 (n + a)) v of
                    Just x ->
                        pong (n - 1) v x

                    Nothing ->
                        Cell a b


pong : Int -> Vector Cell -> Cell -> Cell
pong n v c =
    case c of
        Cell a b ->
            if n <= 0 then
                Cell (b + 1) a

            else
                case Vector.get (modBy 3 (n * 7 + b)) v of
                    Just x ->
                        ping (n - 1) v x

                    Nothing ->
                        Cell b a


sum : Cell -> Int
sum c =
    case c of
        Cell a b ->
            a * 10 + b
''', "sum (ping 100000 (Vector.fromList [ Cell 1 2, Cell 3 4, Cell 5 6 ]) (Cell 3 4))", None, "peak <= 40"),
    ("reuse-tail-yield", '''type Cell
    = Cell (List Int)
    | Empty


find : Int -> Int -> List Int -> Maybe (List Int)
find k i xs =
    if i > 3 then
        Nothing

    else if k == i then
        Just xs

    else
        find k (i + 1) xs


make : Int -> List Int -> Cell
make k xs =
    if k > 0 then
        make (k - 1) xs

    else
        Cell xs


ping : Int -> List Int -> Cell -> Cell
ping n xs c =
    case c of
        Cell a ->
            case find (modBy 4 (n + List.length a)) 0 xs of
                Just x ->
                    if n <= 0 then
                        Cell x

                    else
                        pong (n - 1) xs (make 1 x)

                Nothing ->
                    Empty

        Empty ->
            Empty


pong : Int -> List Int -> Cell -> Cell
pong n xs c =
    case c of
        Cell a ->
            case find (modBy 4 (n * 3 + List.length a)) 0 xs of
                Just x ->
                    if n <= 0 then
                        Cell x

                    else
                        ping (n - 1) xs (make 1 x)

                Nothing ->
                    Empty

        Empty ->
            Empty


size : Cell -> Int
size c =
    case c of
        Cell a ->
            List.length a

        Empty ->
            0
''', "size (ping 100000 [ 1, 2, 3 ] (Cell []))", "3", "peak <= 40"),
    # REUSE-2 2c (Firmiana.Mono.Keep). What the cell holds already is not written: the hit branch of `raise` stores one field, that of
    # `other` the tag alone; a changed colour and swapped subtrees are stored.
    ("keep-fields", '''type Color
    = Red
    | Black


type Tree
    = Leaf
    | Node Color Tree Int Tree


type Pair
    = First Int Tree
    | Second Int Tree


build : Int -> Tree
build n =
    if n <= 0 then
        Leaf

    else
        Node Red (build (n - 1)) n (build (n - 1))


raise : Int -> Tree -> Tree
raise k t =
    case t of
        Node Red l x r ->
            Node Red l (x + k) (raise k r)

        _ ->
            t


swap : Tree -> Tree
swap t =
    case t of
        Node Red l x r ->
            Node Black (swap r) x (swap l)

        Node Black l x r ->
            Node Black r x l

        Leaf ->
            Leaf


other : Int -> Pair -> Pair
other n p =
    case p of
        First x t ->
            if n <= 0 then
                p

            else
                other (n - 1) (Second x t)

        Second x t ->
            if n <= 0 then
                p

            else
                other (n - 1) (First x t)


sum : Int -> Tree -> Int
sum d t =
    case t of
        Leaf ->
            0

        Node c l x r ->
            (if c == Red then
                1

             else
                2
            )
                * d
                * x
                + sum (d + 1) l
                + sum (d + 2) r


sumPair : Pair -> Int
sumPair p =
    case p of
        First x t ->
            x + sum 1 t

        Second x t ->
            1000 * x + sum 1 t
''', "( sum 1 (raise 5 (build 4)), sum 1 (swap (raise 7 (build 4))), sumPair (other 3 (First 2 (build 3))) )", "(175,330,2029)",
     "hit('raise').count('->r') == 1 and hit('raise').count('->s') == 1 and 'h.tag' not in hit('raise') and hit('other').count('->') == 1 and hit('swap').count('->r') == 2"),
    # the token goes to the node that keeps most: of the rotation's three nodes the last two are built in the cells of their own fields
    ("keep-place", '''type Tree
    = Leaf
    | Node Tree Int Int Tree


build : Int -> Int -> Tree
build n x =
    if n <= 0 then
        Leaf

    else
        Node (build (n - 1) (2 * x)) x (x + 1) (build (n - 1) (2 * x + 1))


grow : Int -> Tree -> Tree
grow n t =
    case t of
        Node l k v r ->
            if n <= 0 then
                t

            else
                Node (Node Leaf n n Leaf) n v (grow (n - 1) (Node l k v r))

        Leaf ->
            Leaf


sum : Tree -> Int
sum t =
    case t of
        Leaf ->
            1

        Node l k v r ->
            3 * sum l + 5 * k + 7 * v + 11 * sum r
''', "sum (grow 3 (build 3 1))", "26171577", "'!= NULL) {' in fn('grow') and hit('grow').count('->') == 0"),
    # REUSE-2 2e (Firmiana.Mono.Rc.LateArms): `join` gets the node and its fields, so one arm of `walk` needs both. The other arms still
    # rebuild the node in its own cell: every level but the last is a reuse, and nothing is counted on the way down
    ("late-arms", '''type Tree
    = Leaf
    | Node Tree Int Tree


build : Int -> Int -> Tree
build n x =
    if n <= 0 then
        Leaf

    else
        Node (build (n - 1) (2 * x)) x (build (n - 1) (2 * x + 1))


sum : Tree -> Int
sum t =
    case t of
        Leaf ->
            1

        Node l x r ->
            (3 * sum l + x + 5 * sum r) |> modBy 1000003


walk : Int -> Int -> Tree -> Tree
walk n k t =
    case t of
        Node l x r ->
            if n <= 0 then
                join t l r

            else if modBy 2 k == 0 then
                Node (walk (n - 1) (k // 2) l) x r

            else
                Node l (x + 1) (walk (n - 1) (k // 2) r)

        Leaf ->
            Leaf


join : Tree -> Tree -> Tree -> Tree
join t l r =
    case t of
        Node _ x _ ->
            Node r x l

        Leaf ->
            if sum l > sum r then
                l

            else
                r


rounds : Int -> Tree -> Tree
rounds i t =
    if i <= 0 then
        t

    else
        rounds (i - 1) (walk (modBy 7 i) i t)
''', "sum (rounds 1000 (build 8 1))", "209577", "allocs <= 300 and dup <= 2500"),
    # the same with the node kept by the caller: nothing may be taken out of a shared cell; and the value of a `let` or a condition that
    # uses the node makes the arm settle before it
    ("late-arms-shared", '''type Tree
    = Leaf
    | Node Tree Int Tree


build : Int -> Int -> Tree
build n x =
    if n <= 0 then
        Leaf

    else
        Node (build (n - 1) (2 * x)) x (build (n - 1) (2 * x + 1))


sum : Tree -> Int
sum t =
    case t of
        Leaf ->
            1

        Node l x r ->
            (3 * sum l + x + 5 * sum r) |> modBy 1000003


turn : Int -> Tree -> Tree
turn k t =
    case t of
        Node l x r ->
            if modBy 3 (x + k) == 0 then
                Node r (sum t) l

            else if modBy 3 (x + k) == 1 then
                Node (turn k l) x (turn (k + 1) r)

            else
                let
                    s =
                        turn (k + 2) l
                in
                if sum s > sum t then
                    Node s x l

                else
                    Node l x (Node s k r)

        Leaf ->
            Leaf


rounds : Int -> Int -> Tree -> Int
rounds i acc t =
    if i <= 0 then
        acc + sum t

    else
        rounds (i - 1) (modBy 1000003 (acc * 7 + sum (turn i t))) t
''', "( rounds 50 0 (build 6 1), sum (turn 1 (turn 2 (build 6 1))) )", "(489585,28980)", "live == 0"),
    # REUSE-2 2f (Firmiana.Mono.Rc.TokenCall): `insert` takes a node apart and `mend` builds it again, in the cell that its token parameter
    # brings: one allocation for each key, not one for each level
    ("reuse-call", '''type Tree
    = Leaf
    | Node Int Tree Int Tree


height : Tree -> Int
height t =
    case t of
        Leaf ->
            0

        Node h _ _ _ ->
            h


node : Tree -> Int -> Tree -> Tree
node l k r =
    Node (1 + max (height l) (height r)) l k r


mend : Tree -> Int -> Tree -> Tree
mend l k r =
    if height l > height r + 1 then
        case l of
            Node _ ll lk lr ->
                if height ll >= height lr then
                    node ll lk (node lr k r)

                else
                    case lr of
                        Node _ a x b ->
                            node (node ll lk a) x (node b k r)

                        Leaf ->
                            Leaf

            Leaf ->
                Leaf

    else if height r > height l + 1 then
        case r of
            Node _ rl rk rr ->
                if height rr >= height rl then
                    node (node l k rl) rk rr

                else
                    case rl of
                        Node _ a x b ->
                            node (node l k a) x (node b rk rr)

                        Leaf ->
                            Leaf

            Leaf ->
                Leaf

    else
        node l k r


insert : Int -> Tree -> Tree
insert k t =
    case t of
        Leaf ->
            Node 1 Leaf k Leaf

        Node h l x r ->
            if k < x then
                mend (insert k l) x r

            else if k > x then
                mend l x (insert k r)

            else
                Node h l k r


fill : Int -> Tree -> Tree
fill n t =
    if n <= 0 then
        t

    else
        fill (n - 1) (insert (modBy 1009 (n * 367)) t)


sum : Tree -> Int
sum t =
    case t of
        Leaf ->
            1

        Node h l k r ->
            (3 * sum l + h + 7 * k + 5 * sum r) |> modBy 1000003
''', "sum (fill 3000 Leaf)", "544265", "allocs <= 1100 and 'token: ' in ctext"),
    # the same with trees and cells that the caller keeps; `pick` uses the token on some paths, passes it on to `turned` on others and frees
    # it on the rest; the cells of `Triple` and `Pair` have different size classes
    ("reuse-call-shared", '''type Tree
    = Leaf
    | Node Int Tree Int Tree


height : Tree -> Int
height t =
    case t of
        Leaf ->
            0

        Node h _ _ _ ->
            h


node : Tree -> Int -> Tree -> Tree
node l k r =
    Node (1 + max (height l) (height r)) l k r


mend : Tree -> Int -> Tree -> Tree
mend l k r =
    if height l > height r + 1 then
        case l of
            Node _ ll lk lr ->
                if height ll >= height lr then
                    node ll lk (node lr k r)

                else
                    case lr of
                        Node _ a x b ->
                            node (node ll lk a) x (node b k r)

                        Leaf ->
                            Leaf

            Leaf ->
                Leaf

    else if height r > height l + 1 then
        case r of
            Node _ rl rk rr ->
                if height rr >= height rl then
                    node (node l k rl) rk rr

                else
                    case rl of
                        Node _ a x b ->
                            node (node l k a) x (node b rk rr)

                        Leaf ->
                            Leaf

            Leaf ->
                Leaf

    else
        node l k r


insert : Int -> Tree -> Tree
insert k t =
    case t of
        Leaf ->
            Node 1 Leaf k Leaf

        Node h l x r ->
            if k < x then
                mend (insert k l) x r

            else if k > x then
                mend l x (insert k r)

            else
                Node h l k r


fill : Int -> Tree -> Tree
fill n t =
    if n <= 0 then
        t

    else
        fill (n - 1) (insert (modBy 1009 (n * 367)) t)


sum : Tree -> Int
sum t =
    case t of
        Leaf ->
            1

        Node h l k r ->
            (3 * sum l + h + 7 * k + 5 * sum r) |> modBy 1000003


rounds : Int -> Int -> Tree -> Int
rounds i acc t =
    if i <= 0 then
        acc + sum t

    else
        rounds (i - 1) (modBy 1000003 (acc * 7 + sum (insert (2000 + i) t) + sum (insert (0 - i) (insert (3 * i) t)))) t


type Shape
    = Pair Int Int
    | Triple Tree Int Int
    | None


pick : Int -> Int -> Int -> Shape
pick a b c =
    if modBy 3 a == 0 then
        turned (a + 1) b c

    else if modBy 3 a == 1 then
        Pair (a * b + c) (modBy 17 (a + b * c))

    else if a > 500 && modBy 5 (b + c) == 2 then
        turned b (c + 1) (modBy 11 (a * c))

    else
        None


turned : Int -> Int -> Int -> Shape
turned a b c =
    if modBy 7 (a + b) == 3 then
        Triple Leaf (a - b) (b - c)

    else if modBy 7 (a + b) > 4 && c > 3 then
        Pair (b * 3 - a) (c + a)

    else if modBy 2 (a * c + b) == 0 then
        Triple (Node a Leaf b Leaf) c (a * b - c)

    else
        Pair c (a - 2 * b)


step : Shape -> Shape
step s =
    case s of
        Pair a b ->
            pick (modBy 1009 a) (modBy 101 b) (modBy 13 (a + b))

        Triple t a b ->
            pick (modBy 1009 (a + sum t)) (modBy 101 b) (modBy 13 b)

        None ->
            Pair 5 6


value : Shape -> Int
value s =
    case s of
        Pair a b ->
            a + 3 * b

        Triple t a b ->
            sum t + 5 * a + 7 * b

        None ->
            1


walk : Int -> Int -> Shape -> Shape -> Int
walk i acc kept s =
    if i <= 0 then
        acc + value kept

    else if modBy 10 i == 0 then
        walk (i - 1) (modBy 1000003 (acc * 5 + value s + value (step kept))) s (step s)

    else
        walk (i - 1) (modBy 1000003 (acc * 5 + value s)) kept (step s)
''', "( rounds 60 0 (fill 300 Leaf), walk 3000 0 (Pair 1 2) (Pair 3 4), List.map value [ turned 1 2 3, pick 3 4 5 ] )", "(319966,173408,[-11,142])", "live == 0 and 'token: ' in ctext"),
]

# CR-3 (version C, INTEG-33): the results of these two are slots now, so the cells that REUSE-2 2c is about are not built. The old
# bounds run with version C off; the "-flat" rows are the default build.
ENV = {"reuse-yield": {"FIRMIANA_NO_UNBOXC": "1"}, "reuse-views": {"FIRMIANA_NO_UNBOXC": "1"}}
_BY = {c[0]: c for c in CHECKS}
CHECKS += [(n + "-flat",) + _BY[n][1:4] + (bounds,) for n, bounds in (
    ("reuse-yield", "allocs <= 6100"),
    ("reuse-views", "allocs <= 1100 and dup <= 2000 and 'volatile' not in fn('walk') + fn('tag') and 'volatile' in fn('flip')"))]

# KNOWN-CLO (docs/notes/KNOWN-CLO.md): the modes of fbip/known, loops that hold their state in a closure, each run at n, 2n and 4n. The
# bounds hold for each run (`n` is its size, `stack` the touched KB of the program's stack, fbip/stackprobe.c). With FIRMIANA_NO_KNOWN_CAPS=1
# every row fails: the state is copied in nearly every step, or all the states stay alive until the recursion returns. The output must be that of
# FIRMIANA_NO_KNOWN=1
GROWTH_N = 1000
FLAT = "vec_copy == 0 and copied <= 1 and allocs <= 300 and peak <= 60 and stack <= 24"
GROWTH = [
    ("vclo", FLAT),                                   # `\_ -> w`, w a Vector
    ("vclorep", FLAT),                                # the first closure makes the vector itself
    ("rclo", FLAT),                                   # a record that holds a Vector
    ("lclo", "allocs <= 300 and peak <= 160 and stack <= 24"),                                    # a List of 100, its cells reused
    ("dclo", "allocs <= 300 and peak <= 160 and stack <= 24"),                                    # a Dict of 100 keys, its nodes reused
    ("dvclo", "vec_copy <= n and peak <= 70 and stack <= 24"),                                    # a Dict of Vectors: Dict.update copies (also without Known), nothing stays alive
    ("sclo", "allocs <= n + 300 and peak <= 60 and stack <= 24"),                                 # a String
    ("mutual", FLAT.replace("stack <= 24", "stack <= 130")),                                      # two functions: gcc keeps their calls (the address of the stored value is taken), 24 bytes a step
    ("cclo", "vec_copy == 0 and copied == 0 and peak <= 60 and stack <= 24"),                     # a closure that returns a closure
    ("two", FLAT),                                    # two closures that change places
    ("twocap", FLAT),                                 # one closure over two Vectors, called once
    ("vloc", FLAT),                                   # the loop is a local function
    ("vhelp", FLAT),                                  # no loop: a closure passed to a function that calls it
    ("staged", "vec_copy == 0 and copied <= 1 and allocs <= 4 * n + 300 and peak <= 60 and stack <= 24"),      # a chain of closures over one another (\\k -> h (f k)): handed over in the twins
    ("keepOld", "vec_copy == n and peak <= 60 and stack <= 24"),                                  # called twice: the first call must copy, nothing stays alive
]


# VEC-TASK (docs/notes/VEC-TASK.md): loops of tasks whose callbacks hold the state (fbip/task), at GROWTH_N, 2 and 4 times that: Main in the
# single threaded runtime, Conc in the one with threads. A callback whose Task was run and dropped hands its captured values over.
# The outputs equal those of sums that Python computes, so a Task that is run twice must give its result twice.
PUSHED = "vec_copy == 0 and copied <= 16 and peak <= 80"      # `copied`: the vector grows by doubling
TASKS = [
    ("push", PUSHED), ("set", "vec_copy == 0 and copied <= 1 and peak <= 80"), ("rec", PUSHED), ("map", PUSHED), ("map2", PUSHED), ("sleep", PUSHED),
    ("onError", PUSHED), ("nested", PUSHED),
    ("list", "allocs <= 4 * n + 400 and peak <= 260"),                                            # a List of 100, its cells reused
    ("dict", "allocs <= 4 * n + 500 and peak <= 360"),                                            # a Dict of 100 keys, its nodes reused
    ("twice", "vec_copy <= 2 and copied <= 40 and peak <= 80"),                                   # the loop run twice: only the first step of a run finds the first callback held
    ("twiceHeld", "1 <= vec_copy <= 2 and allocs <= 300 and peak <= 80"),                         # three writes of a held vector, twice: one copy for the run that must keep it
    ("twiceList", "allocs <= 2 * n + 400"),
]
TASKS_CONC = [ ("spawn", PUSHED), ("server", "vec_copy == 0 and copied <= 16"),                    # peak: the messages that wait
               ("twiceSpawn", "vec_copy <= 2 and allocs <= 400") ]                                 # one Task given to two processes


def task_result(mode, n):
    """what fbip/task prints for a mode"""
    def total(xs, a):
        for x in xs: a = (a * 7 + x) % 1000003
        return a
    vec = lambda xs: total(xs, len(xs))
    down = list(range(n, 0, -1))
    if mode == "set": return vec(list(range(1, n + 1)))
    if mode == "list": return total([ x + n for x in range(1, 101) ], 0)
    if mode == "dict": return total([ v for _, v in sorted({ k % 100: k for k in down }.items()) ], 0)
    if mode == "rec": return vec(down) + n
    if mode == "nested": return vec([ 3 * k for k in down ])
    if mode == "twice": return 4 * vec(down)
    if mode == "twiceHeld": return 4 * vec([1, 2, 3] + [0] * (n - 3))
    if mode == "twiceList": return 4 * total([ x + 3 for x in range(1, n + 1) ], 0)
    if mode == "twiceSpawn": return 4 * vec([1] * n + [5, 4, 3, 2, 1])
    return vec(down)


def sh(cmd, cwd=None, env=None):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=600)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--safe", required=True)
    ap.add_argument("--only", default=""); ap.add_argument("--out", default=None)
    a = ap.parse_args()
    only = [x for x in a.only.split(",") if x]
    work = a.out or tempfile.mkdtemp(prefix="fbip.")      # under $TMPDIR; removed at the end unless --out is given
    try:
        return check(a, only, work)
    finally:
        if not a.out: shutil.rmtree(work, ignore_errors=True)


def check(a, only, work):
    elm, safe = os.path.abspath(a.elm), os.path.abspath(a.safe)
    bad = 0
    print("%-20s %-5s %10s %10s %10s %10s %10s %9s %8s" % ("check", "", "allocs", "inplace", "copied", "pap_steal", "clo_steal", "vec_copy", "peak"))
    for name, decls, expr, want, bounds in CHECKS:
        if only and name not in only: continue
        d = os.path.join(work, name)
        shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src"))
        shutil.copy(os.path.join(HERE, "fbip", "elm.json"), d)
        open(os.path.join(d, "src", "Main.fmn"), "w").write(HEAD % (decls, expr))
        rc, so, se = sh([safe, elm, "make", "src/Main.fmn", "--output=x.c", "--rc"], cwd=d, env=dict(os.environ, ELM_HOME=a.elm_home, **ENV.get(name, {})))
        if rc != 0: print("FAIL %s: compile: %s" % (name, (so + se)[-400:])); bad += 1; continue
        rc, so, se = sh(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-DFMN_STATS", "-I", os.path.join(HERE, "..", "targets", "c"), "x.c", "-o", "x", "-lm"], cwd=d)
        if rc != 0: print("FAIL %s: C build: %s" % (name, se[-300:])); bad += 1; continue
        rc, so, se = sh([safe, "./x"], cwd=d)
        m = STATS.search(se)
        if rc != 0 or not m: print("FAIL %s: exit %d %s" % (name, rc, se[-300:])); bad += 1; continue
        allocs, live, peak, dup, drop, reuse_hit, reuse_miss, inplace, copied, pap_steal, clo_steal, vec_copy = [ int(g or 0) for g in m.groups() ]
        ctext = open(os.path.join(d, "x.c")).read()
        missing = []
        def fn(f):                                                                                        # its C (or that of f~unbox)
            text = "".join(re.findall(r"^[^\n;]*\bf\d+_%s(?:_unbox)?\([^\n;]*\)\s*\{\n.*?^\}" % f, ctext, re.S | re.M))
            if not text: missing.append(f)
            return text
        def hit(f):                                                                                       # the stores of its first reuse that keeps fields
            return re.sub(r"(?m)^ *#ifdef FMN_CHECK\n(.*\n)*? *#endif\n", "", (re.findall(r"!= NULL\) \{\n(.*?)\} else \{", fn(f), re.S) or ["->->->->"])[0])
        got = so.strip().split("result: ", 1)[-1]
        ok = live == 0 and eval(bounds, dict(locals())) and not missing and (want is None or got == want)
        print("%-20s %-5s %10d %10d %10d %10d %10d %9d %8d   %s%s%s" % (name, "ok" if ok else "FAIL", allocs, inplace, copied, pap_steal, clo_steal, vec_copy, peak, bounds,
                                                         "   (dup %d, reuse_hit %d, reuse_miss %d)" % (dup, reuse_hit, reuse_miss) if name.startswith(("path-", "reuse-")) else "",
                                                         ("" if want is None or got == want else "   output %s, expected %s" % (got, want)) + ("   no function " + ", ".join(missing) if missing else "")))
        bad += 0 if ok else 1
    bad += growth(elm, safe, a.elm_home, only, work)
    bad += tasks(elm, safe, a.elm_home, only, work)
    print("%d failure(s)" % bad)
    return 1 if bad else 0


def tasks(elm, safe, home, only, work):
    bad = 0
    for prog, prefix, rows in (("Main", "task-", TASKS), ("Conc", "taskmt-", [ t for t in TASKS if t[0] in ("push", "set", "twice", "twiceHeld") ] + TASKS_CONC)):
        rows = [ (m, b) for m, b in rows if not only or prefix + m in only or "task" in only ]
        if not rows: continue
        d = os.path.join(work, prefix + "x")
        shutil.rmtree(d, ignore_errors=True); shutil.copytree(os.path.join(HERE, "fbip", "task"), d)
        rc, so, se = sh([safe, elm, "make", "src/%s.fmn" % prog, "--output=x.c", "--rc"], cwd=d, env=dict(os.environ, ELM_HOME=home))
        if rc == 0: rc, so, se = sh(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-DFMN_STATS", "-I", os.path.join(HERE, "..", "targets", "c"), "x.c", "-o", "x", "-lm", "-lpthread"], cwd=d)
        if rc != 0: print("FAIL %s%s: build: %s" % (prefix, prog, (so + se)[-400:])); bad += 1; continue
        for mode, bounds in rows:
            ok, shown = True, []
            for n in (GROWTH_N, 2 * GROWTH_N, 4 * GROWTH_N):
                rc, so, se = sh([safe, "./x", mode, str(n)], cwd=d)
                m = STATS.search(se)
                if rc != 0 or not m: ok = False; shown.append("exit %d %s" % (rc, se[-200:])); break
                g = [ int(x or 0) for x in m.groups() ]
                v = dict(n=n, allocs=g[0], live=g[1], peak=g[2], copied=g[8], vec_copy=g[11])
                want = str(task_result(mode, n))
                ok = ok and v["live"] == 0 and so.strip() == want and bool(eval(bounds, {}, v))
                shown.append("%d/%d/%d/%d%s" % (v["allocs"], v["copied"], v["vec_copy"], v["peak"], "" if so.strip() == want else " OUTPUT %s, NOT %s" % (so.strip(), want)))
            print("%-20s %-5s allocs/copied/vec_copy/peak at n, 2n, 4n: %s   %s" % (prefix + mode, "ok" if ok else "FAIL", "  ".join(shown), bounds))
            bad += 0 if ok else 1
    return bad


def growth(elm, safe, home, only, work):
    rows = [ (m, b) for m, b in GROWTH if not only or "known-" + m in only or "known" in only ]
    if not rows: return 0
    d = os.path.join(work, "known")
    shutil.rmtree(d, ignore_errors=True); shutil.copytree(os.path.join(HERE, "fbip", "known"), d)
    exes = []
    # LEVEL1-CI: the `stack` bounds count the C compiler's frames. Ubuntu's gcc turns -fstack-protector-strong on by itself, and `ping` of
    # the mode `mutual` takes the address of a local: 32 instead of 24 bytes a step, over the limit at 4n. Off here, as it is in other gccs.
    for name, env in (("x", {}), ("ref", {"FIRMIANA_NO_KNOWN": "1"})):
        rc, so, se = sh([safe, elm, "make", "src/Main.fmn", "--output=%s.c" % name, "--rc"], cwd=d, env=dict(os.environ, ELM_HOME=home, **env))
        if rc == 0: rc, so, se = sh(["gcc", "-std=c99", "-O2", "-fno-stack-protector", "-ffp-contract=off", "-w", "-DFMN_STATS", "-I", os.path.join(HERE, "..", "targets", "c"), name + ".c", "-o", name, "-lm", "-lpthread"], cwd=d)
        if rc != 0: print("FAIL known (%s): build: %s" % (name, (so + se)[-400:])); return 1
        exes.append("./" + name)
    rc, so, se = sh(["gcc", "-shared", "-fPIC", "-O1", os.path.join(HERE, "fbip", "stackprobe.c"), "-o", "probe.so", "-ldl"], cwd=d)
    if rc != 0: print("FAIL known: stackprobe.c: %s" % se[-300:]); return 1
    bad = 0
    for mode, bounds in rows:
        ok, shown = True, []
        for n in (GROWTH_N, 2 * GROWTH_N, 4 * GROWTH_N):
            rc, so, se = sh([safe, "env", "LD_PRELOAD=" + os.path.join(d, "probe.so"), exes[0], mode, str(n)], cwd=d)
            ref = sh([safe, exes[1], mode, str(n)], cwd=d)
            m, k = STATS.search(se), re.search(r"STACK_KB (\d+)", se)
            if rc != 0 or not m or not k: ok = False; shown.append("exit %d %s" % (rc, se[-200:])); break
            g = [ int(x or 0) for x in m.groups() ]
            v = dict(n=n, allocs=g[0], live=g[1], peak=g[2], copied=g[8], vec_copy=g[11], stack=int(k.group(1)))
            same = so == ref[1] and so.strip() not in ("", "?") and not crashed("fbip", ref[0])
            ok = ok and v["live"] == 0 and same and eval(bounds, {}, v)
            shown.append("%d/%d/%d/%d%s" % (v["allocs"], v["copied"], v["peak"], v["stack"], "" if same else " OUTPUT DIFFERS"))
        print("%-20s %-5s allocs/copied/peak/stack KB at n, 2n, 4n: %s   %s" % ("known-" + mode, "ok" if ok else "FAIL", "  ".join(shown), bounds))
        bad += 0 if ok else 1
    return bad


if __name__ == "__main__":
    sys.exit(main())
