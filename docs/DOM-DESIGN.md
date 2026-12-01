# DOM-a: the virtual DOM in C (2026-11-30)

Slice DOM-a of docs/WASM-DESIGN.md. Code: `runtime/fic_vdom.h`, `Ficus/Mono/VDom.hs`, hooks in Kernel, Spec, CGen. Tests:
`ficus-tests/dom/` (gate step `dom`); jsdom 26.1.0 (the newest that runs on node 21) pinned in `ficus-tools/dom/` (Q4).

## 1. Entry and kernels

- **Static view.** `main : Html msg` (Elm's static program) compiles to C: after specialization `main`'s body moves into a value
  clone and `main` becomes `staticView mainView` (Ficus.Mono.VDom, the shape of `Platform.worker init`). The C `main` prints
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

Header `{rc, tag, nptr, cls}`, then the reference fields packed, then scalars; offsets asserted with `FIC_STATIC_ASSERT`, so the
generic release and the FIC_DROP_ALL walk are right on wasm32 too (no 8 byte reference slots; the wasm32 DROP_ALL build of
every case finds nothing alive).

| tag | kind | references | scalars |
|---|---|---|---|
| FFA0 | TEXT | text | |
| FFA1 | NODE | tag, ns, facts, kids | desc |
| FFA2 | KEYED | tag, ns, facts, kids, keys | desc |
| FFA3 | CUSTOM | reserved: only package kernels build one | |
| FFA4 | TAGGER | tagger, node | desc, cin, cout |
| FFA5 | THUNK | node (cache, `fic_nul0` until forced), func, reference arguments | nargs, codes[8], words[8] |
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
  current value equals the new string, `on` for a checkbox). Unknown properties (`textContent`, expandos) change nothing.
- **Styles.** A key with `-` is the CSS name; camelCase becomes dashes (`cssFloat` is `float`, `webkitX` `-webkit-x`); values
  are written as given, `name: value;` joined by a space; `""` removes a declaration. A browser also drops unknown properties
  and invalid values and normalizes (`#FFF` to `rgb(...)`, `0` to `0px`); toHtml does not, so the cases use canonical values.
- **Escaping.** Text: `&`, U+00A0, `<`, `>`. Attributes: `&`, U+00A0, `"` (jsdom 26; newer browsers also escape `<` `>` in
  attributes). Text in HTML `style script xmp iframe noembed noframes plaintext noscript` is raw (`noscript` as a browser with
  scripting; jsdom escapes it, so no case covers it).
- **Void** HTML elements print no children and no end tag; `template` prints no children (they are not its content).
- **XSS checks** are elm/virtual-dom 1.0.5's, as `--optimize` builds them (a refused URI is `""`; the harness builds Elm with
  `--optimize`). 1.0.6 also refuses `svg:script`, leading control characters and `__proto__`; not followed yet.

**jsdom differs from the standard** (C follows the standard; no case covers these): it does not reflect `form.autocomplete`,
`contentEditable`, `spellcheck`, `iframe.sandbox`, `ping`, `autofocus` outside form controls.

## 4. Tests

`ficus-tests/dom/run.py`: 16 static views (the brief's list plus void elements, XSS checks, a 1800 cell table with 300 levels of
nesting, a computed todo view). Each: elm0193 `--optimize` in jsdom against C `--no-rc` and `--rc` (ASan+UBSan, live 0),
wasmtime, and the wasm32 FIC_DROP_ALL build. Memory: RLIMIT_AS 4 GB, ASan `hard_rss_limit_mb=4096`, wasm32 at most 4 GB.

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
