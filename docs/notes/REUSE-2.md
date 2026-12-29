# REUSE-2: constructor reuse for nested patterns and enum literals (design note)

21 Dec 2026, design/reuse2 from c7768bc0, elmficINTEG27b, GCC 16.2 `-O2`. Every figure is a hand edit of generated C
(`docs/notes/REUSE-2/`): outputs equal, no leak, clean under ASan and UBSan.
The script `survey.sh` was removed on 28 Dec, because its compiler `elmficINTEG27b` is no longer kept; its output is in `survey.log`.

## 1. Rule

**Cell tree.** `cellOfPat` returns a tree. An argument of a constructor or `::` pattern may be a variable, a wildcard,
a literal or enum constant (a test), a nullary constructor, or, at a reference field, another cell pattern. An unused
alias is ignored; a used one refuses the pattern.

**Specialization** (`MSpecTree`, first node of the arm). The root is as today: an owned variable that dies at the match
and is not named in the arm. Other dead variables are dropped first (in `removeHelpPrepEQGT` the drop of `dict` makes
`left` unique). Then, from the root down:

- a cell with count 1 whose parents were all taken: each used reference variable takes over its field's count, unused
  reference fields are dropped, the cell becomes a token;
- a cell with a larger count: every used variable in it and below it gets a count, the cell loses one, no tokens in it
  or below.

**Fall-through.** Pattern tests only read: no count changes and no token exists until an arm has matched completely,
so a failed arm leaves the state the next one expects.

**Several tokens.** One token per cell, each consumed exactly once on every path (`MReuse` or `MFreeTok`).
`placeToken` runs once per token, stepping over applications that have one. Among the fitting applications evaluated
unconditionally it takes the one that keeps most fields; otherwise the tail arms, as today.

**Kept fields** (`MReuse tok keep app`). Field i is kept when argument i is the variable the token's pattern binds at
field i, or both are the same literal. C: `if (tok) { the other stores } else { allocate; all stores }`; the header is
written only when the constructor differs. Measured: rbtree 7.68 to 6.77 G instructions.

## 2. Soundness

1. Counts. The reference is S3: a count for each used variable, then a drop of the root. On a unique cell that drop
   would drop every field and free the cell; a count and a drop of one field make a move; a matched child is the same
   step one level down. On a shared cell the rule is S3 itself, and the drop cannot free.
2. A token is unreachable: its count was 1, and its owner was the dead root or a field of a token. Pattern variables
   are loaded at arm entry, so nothing reads it again.
3. Kept field: nothing writes a token before its reuse; the variable's count returns to its field.

## 3. Checker and fault tests

RcCheck recomputes the cell tree from the arm's pattern and verifies: the specialization is the arm's first node and
has that tree; each variable has the field and class of its own cell; each token has its cell's size class and count 0
at the end of every path; a keep set equals the recomputed one. Under `FMN_CHECK` the C compares each kept field with
its argument.

Fault tests (`FIRMIANA_RC_MUTATE=nK`): remove an inner specialization; remove one `MFreeTok`; exchange two tokens; add a
field to a keep set; bind a variable to the wrong cell.

## 4. Owned scrutinee parameter

Proposal: `reuseOwned` on cell trees, on by default, with an off switch. With today's flag no measured program executes more instructions: rbtree -11.6%, rbtree_ck -12.1%; cfold, deriv, both
nqueens, primes_sieve, binary-trees 0.0%. A loser needs a caller that keeps the argument. Micro test `x :: rest -> (x + 1) :: bump rest`: on a kept list +13.6% instructions (+6%
cycles); on a unique list -38% (-40%).

## 5. The 16-byte load

Confirmed: the caller of `ins` loads `r0` and `r1` of the returned node in one 16-byte load (37 to 41% of the samples
of `ins`).

Fix in C99, for any compiler: a pattern load of an 8-byte field is a volatile read,
`fmn_ref v = *(fmn_ref volatile *)&cell->r0;`. On today's C (`vol.py`) it equals the flag on
rbtree. n-body keeps its instruction count exactly (no such load in its loop); the flag costs it 13%. The price: a
repeated load is not merged (deriv +2.3% instructions, the others 0).

n-body's own stall is another one: record copies in 16-byte pieces meet the field pairs SLP stored. Reading the
record field by field and storing only changed fields: 2.11 to 1.20 G cycles, SLP on. That is bench request 4.

## 6. Measured

G cycles/G instructions, best of 5 under load: cycles move by up to 10%, instructions do not. rbtree, rbtree_ck:
10 x 420,000 inserts. Dict: 10^6 inserts; the remove program adds 900,000 removes.

| variant | rbtree | rbtree_ck | Dict insert | Dict remove |
|---|--:|--:|--:|--:|
| now | 6.90/17.40 | 17.40/16.74 | 1.72/1.79 | 7.23/7.71 |
| now, `-fno-tree-slp-vectorize` | 5.72/16.52 | 17.09/15.92 | 1.57/1.76 | 7.23/7.90 |
| now, volatile loads (D) | 5.65/16.48 | 16.54/15.88 | 1.56/1.75 | 6.98/7.74 |
| A trees, literals; B owned | 4.05/7.87 | 15.76/8.68 | 1.77/1.79 | 5.53/5.16 |
| + C kept fields | 3.67/6.77 | 15.39/7.75 | 1.57/1.73 | 5.03/4.64 |
| + E late specialization per arm | | | | 4.77/4.13 |
| + F token to `balance`, inlined | | | 0.82/1.20 | 3.60/3.13 |
| + D | 2.14/5.93 | 14.28/6.94 | 0.72/1.06 | 3.41/3.06 |

With the flag in place of D the last row stays within 7% in cycles. A without B, rbtree: 4.81/10.03. F as a clone with
a token parameter, no kept fields: insert 0.90/1.59, remove 3.97/4.42. n-body, 5 M steps: now 2.11/5.26; flag
2.39/5.95; D 2.13/5.26; field-wise 1.20/4.02.

## 7. What Dict needs beyond the rule

With A to C, Dict.insert still makes 19.8 M of its 21.8 M allocations: `insertHelp` takes the node apart and `balance`
rebuilds it in another function. Two more rules bring it to 1.0 M (remove program: 85.8 M now, 42.1 M, 36.2 M with E,
3.5 M with F):

- **E.** `removeHelp` names `dict` in one arm, so every arm counts `left` and `right`. Specialize the drop in each arm
  that does not name `dict`.
- **F.** A token that an arm would free goes to the call that rebuilds the node: `balance` inlined, or a clone with a
  token parameter.

## 8. Slices (estimated Haskell lines, new modules)

- 2d (40): volatile pattern loads in CGen, off switch; independent.
- 2a (700): cell trees, `MSpecTree` in Rc, CGen, RcCheck, fault tests.
- 2b (80): owned scrutinee by default; count gates change.
- 2c (300): keep sets, placement by kept fields.
- 2e (200): late specialization per arm.
- 2f (400): token to the callee.

## 9. Questions

1. F: inline `balance` (six copies in Dict) or a clone with a token parameter (most of the cycle gain, a third of the
   instruction gain)?
2. Owned scrutinee on by default? Measure the self-hosted compiler first (a heavy run)?
3. Volatile on every 8-byte pattern load, or only where two neighbouring fields are loaded?
4. Order 2d, 2a with 2b, 2c, 2e, 2f?
5. `removeHelpPrepEQGT` receives `dict` and its fields; only inlining it removes most of the 27 M counts left in the
   remove program. Under 2f?

## 10. The narrowing of 2a and 2b as built (REUSE-2B, 23 Dec 2026)

The two losses found by the review (REUSE-2-REVIEW.md) and its missing fault kind. Keep sets are section 11.

- **A token yields** (`Firmiana.Mono.ReuseYield`; off: `FIRMIANA_NO_REUSE_YIELD=1`). A clone is fresh when each result is an object it
  builds. Before a token is placed in a branch, each case in it on the result of a fresh clone gets its own token first; the outer
  token takes another application or none. The late specialization (S6) does the same.
- **Owned only if some call passes an owned value** (`Firmiana.Mono.BorrowCalls`; off: `FIRMIANA_NO_REUSE_CALLERS=1`). Values have three
  levels: a view; a new cell with views in it (`Vector.get`); possibly unique. The levels of parameters and results are a least fixed
  point, found along with the ownership. Only the reuse rule (2b) asks; the other borrow rules are unchanged.
- **Volatile loads only in a branch that stores one of its pattern variables in a new cell** (`CGen.PatLoad.armLoad`; off:
  `FIRMIANA_NO_VOLATILE_ARMS=1`).
- **Fault kind `iK`** (`Rc.MutateIndex`): two variables of one `MSpec` with the same class exchange their field indices.

Both borrow changes can leave a parameter borrowed that part 1 owned, and a tail call to another function of a recursive group that must
drop something after the call then needs stack for each step (10 million steps overflowed 8 MB). The guard of PERF-borrow
(`BorrowPath.groupTailOwned`) owns such parameters again: its baseline is now the inference without the two rules.

With the three switches the C is that of part 1 byte for byte (seven programs of bench/morphic compared). Tests: `reuse-yield`,
`reuse-views`, `reuse-tail-calls` and `reuse-tail-yield` in fbip_check.py; kind `i` in rccheck_faults.py. Results: bench/reuse2/results/measure2c.txt (5 rounds, median, load 2).

Left in lisp: `evalForm` and `quote` stay owned, as `runProgram` does pass `eval` a unique tree, once; the recursion passes views.
That is 0.23 of the 0.67 G instructions that 2b costs there. A rule for it would weigh the calls inside a recursive group more than
the one that enters it.

## 11. Slice 2c as built: keep sets (REUSE-2C, 23 Dec 2026)

`MReuse token kept application`: `kept` lists the fields that the token's cell holds already, and -1 when it has the same constructor.
Off: `FIRMIANA_NO_REUSE_KEEP=1`, which gives the C of 322b0738d byte for byte (nine programs compared).

- **What a cell holds** (`Firmiana.Mono.Keep`) comes from the pattern that matched it: the variable, the Int or Char literal or the
  enumeration constant at each field. A Float literal is never kept (0.0 and -0.0), nor a struct in a box. A name bound again is forgotten.
- **Placement.** Among the fitting applications evaluated on every path the token takes the one that keeps most fields, the first of
  equals; if there is none, each tail arm is searched by itself, as before. `ReuseTree`, `ReuseYield` and the late specialization
  use the same function. The lists are written at the end of the Rc pass; the counts do not change.
- **C** (`CGen.KeepCell`). `if (token) { tag if it changes; the changed fields } else { fresh cell; all fields }`. With
  `-DFMN_CHECK` each kept field is compared with its argument. Storing the changed fields once, after the branch, was tried: cfold
  took 3.8% more instructions, the others did not differ beyond the noise.
- **Checker** (`Firmiana.Mono.KeepCheck`, shares nothing with `Keep`): each entry must follow from the pattern of the enclosing match, on
  the program that goes to the C generator. A field missing from a list is no fault; it is written again.
- **Fault kinds.** `kK` puts a field on a list that does not have it. `cK` claims the header of another constructor, replaces a kept
  argument by another of its class, or binds a kept variable again.

G cycles/G instructions against 322b0738d, 5 interleaved rounds, median, load 2.2 to 2.4 (bench/reuse2/results/keep2c.txt):

| | rbtree | rbtree_ck | Dict insert | Dict remove | lisp | cfold |
|---|--:|--:|--:|--:|--:|--:|
| 322b0738d | 2.90/7.55 | 15.29/8.24 | 1.53/1.63 | 5.56/5.06 | 16.71/53.38 | 0.239/0.296 |
| keep sets | 2.22/5.87 | 15.00/6.83 | 1.55/1.54 | 5.27/4.43 | 16.99/53.02 | 0.221/0.241 |
| change | -23.5/-22.2% | -1.9/-17.2% | +0.8/-5.0% | -5.3/-12.4% | +1.7/-0.7% | -7.6/-18.6% |

Cycles of Dict insert vary by 20% from run to run; over 41 rounds the change is -4.5%. The lisp figure was noise: over 16 alternating pairs, switch on against off,
the change is -1.2% (median; mean -1.7%, standard error 0.5%).
Compile time, instructions with `--optimize`: lisp +0.3%, rbtree +2.3%, the Dict remove program +2.8%, as there is more C to write.
The new modules go through t5: it does not translate a range `[0 ..]` passed to anything but `zip` (R20), and then leaves out the
whole pass and `main` with it. The light gates do not show that; `fixedpoint` does.
Tests: `keep-fields` and `keep-place` in fbip_check.py; kinds `k` and `c` in rccheck_faults.py.

## 12. Slice 2e as built: late specialization per arm (REUSE-2E, 24 Dec 2026)

Off: `FIRMIANA_NO_REUSE_ARMS=1`, which gives the C of perf/reuse2c byte for byte (nine programs compared).

- **Before.** S6 leaves the pattern variables uncounted until the scrutinee dies and specializes its drop there. One arm that names the
  scrutinee and a pattern variable together (`removeHelpPrepEQGT targetKey dict color key value left right`) refused the whole branch.
- **Now** (`Firmiana.Mono.Rc.LateArms`) such an arm settles by itself: at its start the pattern variables it consumes get their counts, the
  others become ordinary views, as S3 did at the start of the branch. The arms where the scrutinee is dead are those of S6, with a
  token and kept fields. The rule applies when at least one such arm consumes a pattern variable.
- **Counts** are those of S3, moved down into the arms; no arm counts more than before.
- **Fault kind `lK`** (`Rc.MutateLate`): the drop is specialized before the arms are chosen, or in an arm that still uses the scrutinee, or
  a variable of a late arm gets a second count. RcCheck needed no change.

G cycles/G instructions against perf/reuse2c (bench/reuse2/results/late2e.txt, load 1.6 to 1.9): Dict remove 4.15/4.43 to 4.13/3.95,
-0.5/-10.9% (5 rounds, median); -1.4/-10.9% over 21 rounds. The estimate of section 6 was -5/-11%. The C of the other eight programs does
not change; Dict insert, the same C, measured +1.1% in cycles, so the change in cycles is within the noise of 5 rounds. Compile time,
instructions: Dict remove +0.3%, lisp and rbtree 0. Tests: `late-arms` (3,259 allocations to 256) and `late-arms-shared` in fbip_check.py;
kind `l` in rccheck_faults.py.

## 13. Slice 2f as built: the token goes to the callee (REUSE-2F, 24 Dec 2026)

Off: `FIRMIANA_NO_REUSE_CALL=1`, which gives the C of perf/reuse2e byte for byte (ten programs compared); also off with
`FIRMIANA_NO_REUSE_TREES=1`, which the identity gates set (`iterbid`: 236 of 236 identical, none by way of identity-expect.txt).

- **Rule** (`Firmiana.Mono.Rc.TokenCall`, a pass after the counts are in). Where a branch frees its token, or takes a cell apart without making
  it one, and calls a function that builds an object of that size class, the call goes to a copy of the function with a token parameter:
  `MReuse token [] (call)`. In the copy the token goes to an application that has none yet, or to a further call of this kind; each other
  arm frees it at its start. Counts do not change.
- **Place.** First a use that is evaluated on every path, by a callee that uses the token on every path; then the tail arms, each by itself;
  then a callee that uses it on some paths.
- **Bounds.** The callee is not recursive, has no captured variables and at most 400 nodes; one copy for each function and size class, at
  most 256 for a program. An original that nothing calls any more goes. `FIRMIANA_TOKEN_STATS=1` lists the copies: Dict and Set programs 1
  (`balance`; its original goes), rbtree, rbtree_ck and deriv 2, lisp 7, the self-hosted compiler 152 (20 originals gone).
- **No kept fields** in the copy: it does not know what the caller's cell holds.
- **Checker.** `mdToken` gives the size class of the parameter. A copy is only the callee of an `MReuse` whose token has that class, never a
  value or a plain call; the parameter is consumed exactly once on every path.
- **Fault kind `fK`** (`Rc.MutateToken`): the call without its token, a token freed before the call, a callee without the parameter, a
  parameter of another size class, a parameter freed before its use.

G cycles/G instructions against perf/reuse2e, 5 interleaved rounds, median, load 1.2 to 2.0 (bench/reuse2/results/token2f.txt). set-window:
a Set of 2,000,000 keys, then 1,500,000 times one key in and one out.

| | Dict insert | Dict remove | set-window | rbtree | rbtree_ck | deriv | lisp |
|---|--:|--:|--:|--:|--:|--:|--:|
| perf/reuse2e | 1.16/1.54 | 3.92/3.95 | 15.13/10.61 | 2.08/5.87 | 14.39/6.83 | 0.233/0.625 | 16.64/53.02 |
| 2f | 0.71/1.47 | 3.05/3.79 | 7.37/10.16 | 2.12/5.43 | 14.24/6.46 | 0.232/0.624 | 16.69/53.37 |
| change | -38.7/-4.7% | -22.2/-4.0% | -51.3/-4.2% | +1.9/-7.6% | -1.0/-5.5% | -0.4/-0.3% | +0.3/+0.7% |

The cycles that 2e did not save show here: with 2f on, switching 2e off costs Dict remove 3.17 to 3.69 G cycles and set-window 7.20 to 10.58
(2e saves 14% and 32%, 9 rounds). lisp loses 0.7% of its instructions, most of it in `allOk`, whose two-word cell is held while the arguments are
evaluated. Compile time, instructions: lisp +1.1%, rbtree +0.2%, Dict remove +0.1%. Tests: `reuse-call` (27,318 allocations to 1,010) and
`reuse-call-shared` in fbip_check.py; kind `f` in rccheck_faults.py. Left: `balance` inlined (its kept fields), and
`removeHelpPrepEQGT`, which still receives a node and its fields (question 5).
