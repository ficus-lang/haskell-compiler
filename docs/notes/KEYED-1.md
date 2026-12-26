# KEYED-1: duplicate keys in Html.Keyed (2026-12-15)

Branch fix/keyed1 from integ/dec15 815d977e (KEYED-JS: integ/dec15b bde6aa98 merged). Question: with duplicate keys the WASM page differs from Elm's. Compared with
elm/virtual-dom 1.0.6 (the tests' version; the keyed diff and the patching are the same text in 1.0.5).

## Result

Firmiana's list of patches, its order and the way the patches are applied were already Elm's, except for one place (A), where Elm's page
is broken and Firmiana's was right. Looking for it showed a second bug of Elm (B), which the WASM side had copied. B is fixed.

**A. Stale `yNextKey` (duplicate keys only; the reported difference).** In `_VirtualDom_diffKeyedKids`, `var yNextKey` and `var
yNextNode` belong to the function, not to the loop's pass. At the last new child there is no `yNext`, and they still hold an earlier
child's key and node. When the next old key equals that stale key, Elm takes the branch "remove x, insert y", compares the next old
child with the stale node and steps over it: an old child stays that the view does not have. From `a q a` to `r a s` the page is
`r a s a` (firmiana-tests/dom/keyed/src/KStale.elm). The child positions are then wrong, so later updates patch wrong nodes or throw.
With unique keys the stale key is always one that the loop has passed on both sides, so the branch cannot be taken.
Firmiana (runtime/fmn_vdom_diff.h) treats the last new child as having no next one. Not changed.

**B. A redraw under `Html.lazy` (unique keys too).** `_VirtualDom_addDomNodesHelp` gives a thunk's patch no DOM node, so when the
lazy node becomes another element, the new DOM node does not reach the caller:
- a keyed child that moves in the same update: the old element is put at the new place (KLazyMove.elm);
- the program's root (`view = lazy f`, whose element changes): the first change is drawn, no later one reaches the page
  (KLazyRoot.elm).

Fix: `locate` in runtime/fmn_wasm_dom.js sets the thunk patch's node. The patches of the diff are the same as before.

**JavaScript output.** It links Elm's kernel, so it had A and B exactly as Elm. KEYED-JS (below) repairs both there too.

## Cases where Elm throws or leaves a broken page

Of 4,000 random sequences of 8 updates (3,200 with duplicate keys, 800 with unique keys), Elm's page was broken in 124:

| | duplicate keys | unique keys |
|---|---|---|
| Elm | 114 broken, 23 of them with an exception | 10 broken, none with an exception |
| Elm with A repaired | 62, 1 | 10, 0 |
| Elm with B repaired | 53, 22 | 0, 0 |
| Elm with A and B repaired | 0 | 0 |

The exceptions are `Cannot read properties of undefined (reading 'elmFs' / 'childNodes' / 'replaceData')` and `domNode.replaceData is
not a function`, in an update after the one that broke the page.

## Test

firmiana-tests/dom/keyed, five cases of the gate step `dom`. KFuzz.elm makes random keyed lists (0 to 12 children, 1 to 9 keys, or
unique ones; nested keyed nodes, text children, event handlers under Html.map, Html.lazy) and draws each twice: by the diff, and from
nothing. fuzz.mjs runs many seeds in one jsdom process. keyed.py checks every update: Firmiana's page equals the fresh one; its HTML, text
nodes and handlers' messages equal Elm's until Elm's page is broken; it equals Elm with A and B repaired always, the kept and moved
nodes too; the native replay has no ASan report and 0 live objects. (From Elm itself the nodes differed in one sequence: B, where
the old node that Elm keeps looks the same as the lost one, seed 4774.) The gate runs seeds 1 to 300 (40 natively) in about 20 s.

KEYED-JS: the same checks on the JavaScript output, dev and `--optimize`; the three small programs also with `--debug`,
`--dom-recover=on` and as `.fmn`. KProto.elm is KFuzz with the key `__proto__` (100 sequences, 20 natively).

## KEYED-JS: the repairs in the JavaScript output (2026-12-15)

`Firmiana.JsDomPatch`, when a program is linked; no switch; each repair as a whole or not at all (a kernel with another text stays Elm's):
- A, only for a program that reaches `VirtualDom.keyedNode` or `keyedNodeNS` (so Html.Keyed and Svg.Keyed): the branch "remove x,
  insert y" of `_VirtualDom_diffKeyedKids` also asks for a next new child (`xNext && yNext && xNextKey === yNextKey`).
- B, only for one that reaches `VirtualDom.lazy` to `lazy8` (so Html.Lazy and Svg.Lazy): a thunk's patch gets its DOM node in
  `_VirtualDom_addDomNodesHelp`.

elm/browser's debugger uses keyed and lazy nodes itself, and the dependency graph of every browser program leads to it. It does not
count: a program has the same repairs with and without `--debug`, and one without such nodes keeps its JavaScript, also with `--debug`.

**Versions.** Checked with each of 1.0.0 to 1.0.6 (1.0.0 and 1.0.1 with elm/browser 1.0.0): the three small programs, 80 sequences of KFuzz and
40 of KProto with dev, `--optimize`, `--debug`, and dev, `--optimize` and `--debug` with `--dom-recover=on`; 40 sequences as `.fmn`. In
1.0.0 and 1.0.1 `newMatch` and `oldMatch` are stale in the same way, and Elm draws a wrong page or throws with unique keys too (37 of
the 80 sequences; 1.0.2 repaired that part). Repair A sets both at each pass there, with 1.0.2's text.

**The key `__proto__`.** `changes["__proto__"]` is `Object.prototype` before any key is stored, so Elm takes the key for a used one
and goes on with `__proto___elmW6BL`, as for `constructor`. The pages are right, in Elm too (apart from A and B), and
the same nodes are kept in Elm, JavaScript and WebAssembly. Nothing was changed for it.

**Programs that change.** Of the programs whose JavaScript the gates compare with Elm's: compat/elmui-table, elm-ui-form and markdown-elmui (A,
through elm-ui). None of the jsid fixtures, of corpus/apps, webhttp, webfile, and of webhtml only BDoc-debug (A; compared by its page).
The others are the programs of `dom` and `compat3` that use these nodes themselves. All are in firmiana-tests/jsid-expect.txt. Every other
program of firmiana-tests and corpus/apps that builds by itself has the same JavaScript as with integ/dec15b's compiler (dev,
`--optimize`, `--debug`); jsid_diff.py accepts the two repairs in their own functions only.

**Cost.** Headless Chrome, `--optimize`, against integ/dec15b's compiler, interleaved runs (firmiana-tests/compat3/bench/bench.py; the machine was
not idle), limit 2 %:

| | change of the median | runs |
|---|---|---|
| BKeyed, 1,000 keyed items reordered 1,000 times | +0.6 % (the same compiler twice: -0.6 %) | 60 |
| BReplace, every second of 1,000 keyed items replaced, 1,000 times | +0.2 % | 15 |
| BLazy, 1,000 changing rows under Html.lazy2, 1,000 times | -1.6 % | 15 |

So no cost that can be told from noise.

### Release note

> **Html.Keyed and Html.Lazy draw the view where Elm does not.** Two bugs of Elm's virtual DOM are repaired in JavaScript output and
> in WebAssembly. With two children of one key, Elm could keep an old child that the view no longer has, and throw in a later
> update. And when a node under `Html.lazy` became another element, Elm lost the new element if its keyed entry moved in the same
> update, or if it was the whole view. Only the JavaScript of programs that use keyed or lazy nodes changes, by one condition or one
> line; there is no switch. Keys should still be unique: with a duplicate, which old node is kept is not defined. Repair B also fixes elm/virtual-dom#110, which Elm 0.19.3 fails.
