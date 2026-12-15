# KEYED-1: duplicate keys in Html.Keyed (2026-12-15)

Branch fix/keyed1 from integ/dec15 815d977e. Question: with duplicate keys the WASM page differs from Elm's. Compared with
elm/virtual-dom 1.0.6 (the tests' version; the keyed diff and the patching are the same text in 1.0.5).

## Result

Ficus's list of patches, its order and the way the patches are applied were already Elm's, except for one place (A), where Elm's page
is broken and Ficus's was right. Looking for it showed a second bug of Elm (B), which the WASM side had copied. B is fixed.

**A. Stale `yNextKey` (duplicate keys only; the reported difference).** In `_VirtualDom_diffKeyedKids`, `var yNextKey` and `var
yNextNode` belong to the function, not to the loop's pass. At the last new child there is no `yNext`, and they still hold an earlier
child's key and node. When the next old key equals that stale key, Elm takes the branch "remove x, insert y", compares the next old
child with the stale node and steps over it: an old child stays that the view does not have. From `a q a` to `r a s` the page is
`r a s a` (ficus-tests/dom/keyed/src/KStale.elm). The child positions are then wrong, so later updates patch wrong nodes or throw.
With unique keys the stale key is always one that the loop has passed on both sides, so the branch cannot be taken.
Ficus (runtime/fic_vdom_diff.h) treats the last new child as having no next one. Not changed, now documented there.

**B. A redraw under `Html.lazy` (unique keys too).** `_VirtualDom_addDomNodesHelp` gives a thunk's patch no DOM node, so when the
lazy node becomes another element, the new DOM node does not reach the caller:
- a keyed child that moves in the same update: the old element is put at the new place (KLazyMove.elm);
- the program's root (`view = lazy f`, whose element changes): the first change is drawn, no later one reaches the page
  (KLazyRoot.elm).

Fix: `locate` in runtime/fic_wasm_dom.js sets the thunk patch's node. The patches of the diff are the same as before.

**JavaScript output.** It links Elm's kernel, so it has A and B exactly as Elm. Not changed: every browser program's JavaScript would
differ from Elm's. `Ficus.JsDomPatch` could make both repairs (a line each; `repair` in keyed.py is the text) if this is wanted.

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

ficus-tests/dom/keyed, four cases of the gate step `dom`. KFuzz.elm makes random keyed lists (0 to 12 children, 1 to 9 keys, or
unique ones; nested keyed nodes, text children, event handlers under Html.map, Html.lazy) and draws each twice: by the diff, and from
nothing. fuzz.mjs runs many seeds in one jsdom process. keyed.py checks every update: Ficus's page equals the fresh one; its HTML, text
nodes and handlers' messages equal Elm's until Elm's page is broken; it equals Elm with A and B repaired always, the kept and moved
nodes too; the native replay has no ASan report and 0 live objects. (From Elm itself the nodes differed in one sequence: B, where
the old node that Elm keeps looks the same as the lost one, seed 4774.) The gate runs seeds 1 to 300 (40 natively) in about 20 s.

Open: the key `__proto__`, for which Elm's `changes` object would get a prototype, is not in the test's alphabet (`constructor` is).
