# DOM-a to DOM-d1: the virtual DOM in C, browser programs, events and Browser.Events (2026-11-30, 2026-12-01)

Slice DOM-a of docs/WASM-DESIGN.md. Code: `runtime/fmn_vdom.h`, `Firmiana/Mono/VDom.hs`, hooks in Kernel, Spec, CGen. Tests:
`firmiana-tests/dom/` (gate step `dom`); jsdom 26.1.0 (the newest that runs on node 21) pinned in `firmiana-tools/dom/` (Q4).

## 1. Entry and kernels

- **Static view.** `main : Html msg` (Elm's static program) compiles to C: after specialization `main`'s body moves into a value
  clone and `main` becomes `staticView mainView` (Firmiana.Mono.VDom, the shape of `Platform.worker init`). The C `main` prints
  `toHtml` of the global and a newline. `msg` is free; its key part is `CRef`.
- **Direct kernels.** elm/html and elm/svg call `Elm.Kernel.VirtualDom.node`, `attribute`, ... themselves, so those are kernels by
  their default ids `elm/core:VirtualDom.<name>`: text, node, nodeNS, keyedNode, keyedNodeNS, style, property, attribute,
  attributeNS and the six XSS checks. A bare kernel reference (`text = Elm.Kernel.VirtualDom.text`) is now a constant or
  partial application (Spec, `VirtualDom` only).
- **Keyed kernels.** `map`, `mapAttribute`, `on`, `lazy` .. `lazy8` are kernels by their wrapper id
  (`elm/virtual-dom:VirtualDom.<name>`), so the key gives the classes of their polymorphic values (alphabetical variables:
  `a` .. `h`, `msg`).
- **Ownership.** Every kernel borrows and counts what it keeps; `lazyN` consumes its N arguments (`b` then `o`s).
- `Node` and `Attribute` are reference classes; `Debug.toString` prints `<internals>`.

## 2. Representation as built

Header `{rc, tag, nptr, cls}`, then the reference fields packed, then scalars; offsets asserted with `FMN_STATIC_ASSERT`, so the
generic release and the FMN_DROP_ALL walk are right on wasm32 too (no 8 byte reference slots; the wasm32 DROP_ALL build of
every case finds nothing alive).

| tag | kind | references | scalars |
|---|---|---|---|
| FFA0 | TEXT | text | |
| FFA1 | NODE | tag, ns, facts, kids | desc |
| FFA2 | KEYED | tag, ns, facts, kids, keys | desc |
| FFA3 | CUSTOM | reserved: only package kernels build one | |
| FFA4 | TAGGER | tagger, node | desc, cin, cout |
| FFA5 | THUNK | node (cache, `fmn_nul0` until forced), func, reference arguments | nargs, codes[8], words[8] |
| FFA6 | FACT | key, value [, tagger] | kind, cin, cout |
| FFA7 | FACTS | keys, vals | |
| FFA8 | MAP | keys, vals | kind |
| FFA9 | NSVAL | ns, value | |

- `ns` is a String, "" for none (Elm's `undefined`: both use `createElement`). `kids` and `keys` are JsArrays (keys parallel
  to kids). `desc` is Elm's `descendantsCount` (a thunk counts 0, as in Elm; a tagger 1 + its node's).
- **Facts** are Elm's organized object exactly: one ordered map in JavaScript property order (canonical array index keys first,
  ascending, then insertion order; a repeated key keeps its place, the last value wins). A property maps to its Json value
  (`className` concatenated with `_VirtualDom_addClass`'s truthiness and string conversion); a category key (`a0` events, `a1`
  styles, `a3` attributes, `a4` namespaced) maps to a MAP, placed where its first fact appeared. Attribute `class` values
  concatenate. Fact kinds keep Elm's numbering (EVENT 0, STYLE 1, PROP 2, ATTR 3, ATTR_NS 4).
- **Events** are stored, not run: a MAP of events holds the EVENT facts (the Handler). `mapAttribute` on an event makes a FACT
  with three references (key, the inner fact, the function) and the class codes of the function's argument and result; other
  facts map to themselves.
- **Thunk** arguments: references (code `p`, a record or tuple boxed) among the packed references; scalars in `words`.

## 3. toHtml rules

`toHtml` simulates `_VirtualDom_render` on an ordered attribute list and serializes it like the parent's `innerHTML`.

- **Names.** `createElement` lowercases the tag; a `nodeNS` element keeps its qualified name (as jsdom: `svg:script`). `setAttribute`
  lowercases the name on HTML elements only (`viewBox` stays on SVG). Namespaced attributes print `xml:`, `xmlns:`, `xlink:` plus
  the local name, else their qualified name; `setAttributeNS` on the same namespace and local name keeps the place.
- **Order.** Attributes appear in the order they are first set: facts in their object order; within a category in its order;
  `style` when the first declaration is set.
- **Properties** (HTML namespace, a table from the HTML standard's IDL): string, boolean (`""` or removed), long and unsigned long
  (JavaScript ToNumber, ToInt32), double, `true`/`false` (`draggable`, `spellcheck`), `translate`, `hidden` (`until-found`),
  `contentEditable`. `id` on every element; `className` except on SVG (read-only there: Elm's strict code throws). An input's
  `value` reflects only in the default modes (hidden, submit, image, reset, button, checkbox, radio); changing the type from the
  value mode to a default mode writes a non-empty value into the attribute. Elm's guard for `value` is kept (unchanged when the
  current value equals the new string, `on` for a checkbox). `textContent` is the element's text, before the children. The static C renderer also prints the live state of form controls (rev 383),
  which a browser's serializer does not: an input's `value` as the attribute, a textarea's as its content, `checked` and `selected`
  as attributes. Every other property (a select's `value`, expandos) changes nothing: a documented limit.
- **Styles.** A key starting with `--` is dropped (Elm's `node.style[key]` ignores custom properties); another key with `-` is the CSS name; camelCase becomes dashes (`cssFloat` is `float`, `webkitX` `-webkit-x`); values
  are written as given, `name: value;` joined by a space; `""` removes a declaration. A browser also drops unknown properties
  and invalid values and normalizes (`#FFF` to `rgb(...)`, `0` to `0px`); toHtml does not, so the cases use canonical values.
- **Escaping.** Text: `&`, U+00A0, `<`, `>`. Attributes: `&`, U+00A0, `"` (jsdom 26; newer browsers also escape `<` `>` in
  attributes). Text in HTML `style script xmp iframe noembed noframes plaintext noscript` is raw (`noscript` as a browser with
  scripting; jsdom escapes it, so no case covers it).
- **Void** HTML elements print no children and no end tag; `template` prints no children (they are not its content).
- **XSS checks** are elm/virtual-dom 1.0.6's, as `--optimize` builds them (a refused URI is `""`; the harness builds Elm with
  `--optimize`), whatever version the project lists (decision rev 294, DOM-b). **A 1.0.5 project differs from Elm** in three cases
  1.0.5 lets through: a tag ending in `:script` (`svg:script` becomes `p`), control characters before `javascript:` or
  `data:text/html` (refused), the property `__proto__` (renamed `data-__proto__`).

**jsdom differs from the standard** (C follows the standard; no case covers these): it does not reflect `form.autocomplete`,
`contentEditable`, `spellcheck`, `iframe.sandbox`, `ping`, `autofocus` outside form controls.

## 4. Tests

`firmiana-tests/dom/run.py`: 16 static views (the brief's list plus void elements, XSS checks, a 1800 cell table with 300 levels of
nesting, a computed todo view). Each: elm0193 `--optimize` in jsdom against C `--no-rc` and `--rc` (ASan+UBSan, live 0),
wasmtime, and the wasm32 FMN_DROP_ALL build. Memory: RLIMIT_AS 4 GB, ASan `hard_rss_limit_mb=4096`, wasm32 at most 4 GB.

## 5. What DOM-b needs

- **Diff** walks NODE/KEYED/TAGGER/THUNK with Elm's index scheme: `desc` is there; FACTS/MAP iterate in the order Elm's
  `for (key in facts)` does, so `_VirtualDom_diffFacts` ports directly (a removed key gives `undefined`: a patch must say
  "remove"; MAP values are Strings, NSVALs or EVENT facts).
- **Thunk** equality: Elm compares references. Use pointer equality for `p` words and `func`, bit equality for scalars; a boxed
  record is a fresh box per call, so compare boxes shallowly (field words) or accept a recomputation (view is pure: only speed
  changes). The cache slot is written once per thunk; the diff must move it to the new thunk as Elm does (`y.__node = x.__node`).
- **Events** (DOM-c): a mapped event applies its functions innermost first (`cin`/`cout`: their word classes);
  `_VirtualDom_equalEvents` compares only the handler's constructor.
- **Patch protocol:** facts go to the shim as category, key and value; the reflection table is a test oracle only (the real DOM
  reflects), so its approximations cannot reach the patches.
- Browser programs (sandbox, element) need their own entry shape; `staticView` stays for `main : Html msg`.

## 6. DOM-b: diff, patches, frames, Browser.sandbox and Browser.element (2026-12-01)

Code: `runtime/fmn_vdom_diff.h` (diff, buffer, frames), `runtime/fmn_wasm_dom.js` (appended to the shim), `overlay/FmnOverlayBrowser.elm`,
`Firmiana/Mono/BrowserProgram.hs`. Tests: `firmiana-tests/dom/browser/` (step `dom`), driver `firmiana-tools/dom/drive.mjs`.

- **Diff.** A port of `_VirtualDom_diffHelp` .. `removeNode` (1.0.5 = 1.0.6): the same patch kinds, order and keyed entries
  (`_elmW6BL` duplicates, end inserts, moves with sub-patches). Equality is Elm's `===`: strings by content, Json numbers by value,
  other objects by pointer, a closure without captures by its code. Html.Lazy compares the function and each argument by that rule
  and a record argument (a box, code `s` with its size) field by field. A hit moves the cache to the new thunk. Events compare
  the Handler's constructor and decoder pointer (only listener bookkeeping depends on it until DOM-c).
- **Addressing.** Elm finds a patch's node through the old tree's indices before applying anything; each patch here carries the
  path of child positions (taggers and thunks are their node's DOM node), resolved by the shim for all patches first. A thunk patch's
  own node stays unset, as in Elm (read, not covered by a case: Elm then keeps the old root after a redraw inside a root thunk).
- **Buffer** (one per frame, header comment of `fmn_vdom_diff.h`): 32 bit words, then string bytes as (offset, length); entries, then
  nested patches; vnodes serialized for redraw, append and inserts; facts in Elm's object order with categories inline. One import
  `firmiana.dom_patch(ptr, len)`; the shim copies the bytes out before decoding. The shim's applier is `_VirtualDom_applyPatchesHelp`,
  `applyPatch`, `applyPatchReorder`, `render`, `applyFacts` ported.
- **Frames.** `fmn_browser_start` draws once inside init, before the init commands, as `_Browser_makeAnimator` does. An update sets
  a wish (`fmn_wasm_frame_wanted`); the shim runs Elm's three-state animator with `requestAnimationFrame` (or `setTimeout` 1000/60)
  and calls `fmn_wasm_frame` (view, diff, import). The root is `_VirtualDom_virtualize` of `node` (`fmn_wasm_dom_root`). Natively
  every update draws (`FMN_DOM_TRACE=1`: a line per frame, and the counts per patch kind at the end).
- **Programs.** `Browser.sandbox` and `Browser.element` are redirected to the overlay, which calls `browserProgram`: the specializer
  takes it as `Platform.worker` plus a view clone (`firmiana:Browser.view` in main's worker call). CliProgram's unfolding puts main's
  record into init; `substLifted` puts it into update, subscriptions and view and turns `{..}.update` back into a direct call.
  Element's flags are keyed by exact type (`forcedExact`). elm/virtual-dom is importable by overlays (Details, L42). Not supported:
  a user function wrapping Browser.element (one unfolding level, as Cli.program; DOM-c: a compile error says so).
- **Refusals.** In a browser program the runtime's `Cli` and `FileSystem` (by their marker definitions) are compile errors; a stdin
  read joins them when it exists.
- **Shim timer.** A timer already armed for no later than the new deadline is kept: re-arming a due timer cost node's 1 ms minimum
  and ran it after timers set since (Elm's outgoing port manager sleeps 0 between messages).

**Tests** (`run.py`: 16 static views, 13 browser programs, 1 refusal = 30). Each browser case: elm0193 `--optimize` and the WASM
reactor driven by the same script in jsdom 26.1.0 (fake clock: timers with node's delay rule, intervals, frames every 16 ms;
flags, port sends, port outputs), `body.innerHTML` after init and every changed frame equal; the reactor again with
`FMN_DROP_ALL` (stop: nothing alive); native `--rc` ASan+UBSan, live 0. Coverage over the cases: every patch kind, lazy hits and
misses, keyed moves. elm0193 and Firmiana build in separate project copies (`elm-stuff/0.19.3/o.dat` is not shared).

**For DOM-c.** Done in section 7 (handler and chain ids, the eventNode chain, Elm's decoder equality, isSync: only `stopPropagation`
draws at once, as `_VirtualDom_makeCallback` passes it). `divertHrefToApp` belongs to DOM-d.

## 7. DOM-c: events (2026-12-01)

Code: `runtime/fmn_vdom_event.h` (new, after the diff), hooks in `fmn_vdom_diff.h`, `fmn_vdom.h` (EVH, `fmn_vdom_on_ev`),
`fmn_wasm_dom.js`, `fmn_wasm_shim.js`; `overlay/FmnOverlayBrowser.elm` (`on`, `onEvent`); `Firmiana.Mono.VDom.onEventId`,
`BrowserProgram.wrapperErrors`. Tests: `firmiana-tests/dom/browser/src/BE*.elm` and `RefuseWrap.elm`.

**Protocol additions.** An event item is `[0, key, h, id]` (id: a handler id) or `[0, key, 255]`; a tagger vnode is `[2, chain id,
vnode]` (C collapses nested taggers as Elm's render does); a TAGGER patch carries the new chain id; every patch carries `edepth`
after its path: 0 for the program's eventNode, else k + 1 for the `elm_event_node_ref` of the node at the first k steps (the
innermost tagger above it, as `_VirtualDom_addDomNodesHelp` threads it). Exports: `fmn_wasm_event_decode(id, json, n)` (-1 misses,
0 nothing, else 1 | 2 stop | 4 prevent), `fmn_wasm_event_misses`, `fmn_wasm_event_send(chains, n, sync)` (returns the next deadline),
`fmn_wasm_event_release(id)`. `fmn_wasm_frame_wanted` returns bits: 2 a synchronous draw (pending becomes extra), 1 a frame wish.

**Ids.** A slot table keeps each id's object alive (an EVENT fact with its mapAttribute facts; a chain of tagger functions with
their class codes). The shim releases an id when it replaces it (same-kind handler, tagger patch) and through a
FinalizationRegistry when the listener or eventNode is collected, the lifetime Elm's garbage collector gives; stop frees the rest.
So an event equal by `_VirtualDom_equalEvents` keeps its old handler, as in Elm.

**Handler values.** In a project with elm/browser `VirtualDom.on` is redirected to the overlay's `on`, which passes `Tuple.first`,
`Tuple.second`, `.message`, `.stopPropagation`, `.preventDefault` to the kernel `onEvent`: C reads `(msg, Bool)` and the Custom
record through those closures, never their layouts. Equality: elm/json's `_Json_equality` (functions and `succeed`/`null`
constants by `===`). A closure equals another of the same code only when both are static: one that captures only scalars has
`nptr` 0 (a DOM-b bug: `onClick (f n)` kept the old `n`).

**The event object** cannot cross. The brief's choice: JSON through linear memory, written right after its allocation. The
snapshot is demand-driven: a host object is a partial object (key `"\u0000"`: `[path, own keys, all keys]`), a field it lacks is
`{"\u0000": null}`; arrays, FileLists and plain objects go whole. The decoder runs in a copy of `fmn_jd_run` that records a miss
where it reads past the snapshot (a field, or the keys for keyValuePairs/dict (own, as elm/json) or `Decode.value` (every
enumerable key)); the shim extends a per-event-type trie and calls again (at most 64 rounds; usually one once the trie is warm).
`fmn_json.h` is unchanged, so other programs' C text is too.

**Order as `makeCallback`:** decode; `stopPropagation`, `preventDefault`; tagger chain ids up the eventNode chain (innermost first,
each chain innermost function first; mapAttribute functions before them); `sendToApp` with isSync = stopPropagation.

**Equals Elm:** every case's `body.innerHTML`, form control values, port values and each event's `defaultPrevented` and whether it
reached the document. **Does not:** a value kept from `Decode.value` on a host object has only the fields read during the event
(nested host objects empty); `decodeValue` inside a handler on such a value sees no misses; functions, symbols, bigints and
`undefined` read as absent, NaN and infinities as null; a listener on an eventNode Elm would leave undefined drops the message
(Elm throws); an event at exactly a timer's instant may run in another order in the fake clock (shim's one re-armed timeout).

**Programs.** A browser program without effect managers now parks in an empty `fmn_sched_run` (the reactor kept running its
teardown at init: events found a freed model); `fmn_wasm_stop` runs its teardown. A function of the program's own that wraps
`Browser.sandbox`/`element` is a compile error naming it and the supported forms (not unfolded: lambdas lifted out of it would need
`substLifted` too).

**Tests** (36): DOM-b's 30, BEBasic, BEMap, BELazy, BEDecode, BETiming, RefuseWrap. `drive.mjs` takes `events`; a sandbox's native
`--rc` run replays the WASM run's listener calls (`FMN_EVENT_TRACE`, `FMN_DOM_EVENTS`) under ASan+UBSan, live 0.

**For DOM-d.** `divertHrefToApp` (application links), `Browser.Events` (document and window listeners through the same snapshot
path), `Browser.Dom`; native replay for programs with effects (the scheduler owns the loop); a decoder-driven prefetch could replace
the warm-up round.

## 8. DOM-d1: Browser.document, Browser.application, Browser.Events (2026-12-01)

Code: `Firmiana/Mono/BrowserFx.hs`, `runtime/fmn_browser.h` (new), `overlay/FmnOverlayBrowser.elm` (document, application, navigation),
`BrowserProgram` (three program ids, extra worker fields), hooks in Spec, CGen, `fmn_vdom_diff.h`, the shim. Tests: `BDoc`, `BApp`,
`BGKeys`, `BGWin`, `BGAnim`, `RefuseWorkerEvents`.

- **Programs.** `document` and `application` are overlay functions over `browserDocument`/`browserApplication` (taken as
  `browserProgram`). The view clone returns `(title, body node)`; C sets the title after the frame's patches when it changed (the
  shim applies Elm's `title !== doc.title` test). An application adds two clones named in main's worker call: `urlChange`
  (Elm's `key()`: onUrlChange of the location) and `urlRequest` (the link's href: Internal when protocol, host and port equal the
  page's). `fmn_wasm_dom_kind` tells the shim to take over `document.body`; `divertHrefToApp` is the shim's, on rendered `a` elements.
- **Navigation** is redirected to the overlay: `Task.perform never (navigate op url)`. The binding calls the host (pushState,
  replaceState, go, location =, reload), then for push, replace and go sends onUrlChange at once, as Elm does inside its binding.
  Natively `pushUrl`/`replaceUrl` change a native location (`FMN_LOCATION`, else `http://localhost/`).
- **Browser.Events and AnimationManager** compile from elm/browser's source. Their kernels are scheduler bindings (kinds 80 to 83, a
  patch of `fmn_sched.h` only in programs that call `fmn_bx_`): `on` parks a process per listener (the shim adds it, passive; kill
  removes it); an event runs `sendToSelf event` in a new process while the event is live, and `decodeEvent` decodes with DOM-c's
  misses, asking the shim to grow the live event's snapshot (`dom_more`) until nothing is missing. `rAF` completes in the next
  frame with `Date.now()`, `now` at once. `visibilityInfo`'s record is let-polymorphic in Elm's code (each access typed alone), so
  the specializer reads `info.change`/`info.hidden` as the strings every current browser gives.
- **Frame order.** The stepper now tells the shim at once (`dom_step`), so the animator's `requestAnimationFrame` precedes those of
  the step's commands, as in Elm (`fmn_wasm_frame_wanted` is gone).
- **Refused:** Browser.Events or Navigation without a page (a worker).
- **Native replay** (item 4): the WASM run traces its host calls with their times (`E` view listener, `G` Browser.Events listener,
  `F` frame, `U` popstate, `R` diverted link); natively every browser program's event loop (`BrowserFx.patchReplay`, also over IO's
  loop) runs each line before the first timer due after it, the virtual clock moved to its time. Every case replays, ASan+UBSan.

**Equals Elm** (jsdom, same script): body, title, location and port values after every frame and event in all 5 cases: keys, mouse,
subscriptions toggled, failing decoders, resize through `target.innerWidth`, visibility, animation frames with the view's one-frame
lag, links (internal, external, other port; modifier, `target`, `download` not diverted), push/replace/back/forward with Elm's double
onUrlChange, browser history steps, fragment `load`. **Not covered:** `load` of another page and `reload` (jsdom cannot navigate);
nothing else of DOM-d.

**Browser.Dom** (item 3): the seven functions are overlay functions over the kernel `domCall op request` (binding kind 84), which
the shim answers in the next animation frame in request order, as Elm's `_Browser_withNode`/`withWindow` (`dom_call`,
`fmn_wasm_dom_done`): JSON of the values, decoded in Elm into Viewport and Element, or a failure with the id (`NotFound`). Natively a
traced `D` line answers the oldest pending call. BDom equals Elm: every call, NotFound for all five that take an id, focus and blur
events, a chain of two calls; jsdom has no layout, so the sizes are zeros on both sides (setViewportOf's scroll values do show).
