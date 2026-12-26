# WEB kernels audit

30 Nov 2026. Read only, from ficus ddb3f73c. This note lists what the C path (and so the WASM path) lacks to run Elm web programs,
so that the WEB and DOM slices can be sized. Nothing was changed. Section 5 (added by WEB-misc) records its results.

## Method

- Kernel names: every `Elm.Kernel.<M>.<f>` that each package's Elm sources reference, taken from the package cache (core 1.0.5,
  browser 1.0.2, html 1.0.1, virtual-dom 1.0.5, http 2.0.0, json 1.1.4, time 1.0.0, random 1.0.0, url 1.0.0, file 1.0.5,
  bytes 1.0.8, parser 1.1.0, regex 1.0.0, svg 1.0.1).
- C side: the kernel table in `compiler/src/Firmiana/Mono/Kernel.hs` (`kernelArityTable`, `jsonKernels`, `bytesKernels`,
  `regexKernels`, `effectKernels` in `Firmiana/Mono/Effects.hs`), the overlays in `overlay/` and the headers in `runtime/`.
- Confirmed with 13 small probe programs built with `bin/elmficW01 make X.elm --output=X.c` (the FIRMIANA error lists each missing
  kernel by name). The programs that compiled were also built with gcc and run. Gates were not run.

## 1. Kernel table

"Yes" means the program compiles to C and runs. The sizes for missing kernels are estimates [A]: C lines, plus JS shim lines where a
browser host is needed.

| Package | Kernel module | Functions referenced from Elm | On C | Missing: est. lines |
|---|---|---|---|---|
| core | Basics, Bitwise, Char, String, Utils, List, JsArray, Debug | all (incl. `List.map2..5`, `sortBy`, `sortWith`, `Char.toLocale*`, `Debug.toString`) | yes | 0 |
| core | Platform, Scheduler, Process | `worker batch map sendToApp sendToSelf`, `succeed fail andThen onError spawn kill`, `sleep` | yes | 0 |
| json | Json | 32 (`decode*`, `map1..8`, `oneOf`, `andThen`, `run`, `runOnString`, `encode`, `wrap`, `addField`, `addEntry`, `empty*`) | yes (`fmn_json.h` + `FmnOverlayJson`) | 0; a host handle `Value` node for DOM events is DOM-c |
| bytes | Bytes | `width`, `getHostEndianness`, read/write via overlay | partial | `getHostEndianness`: 5 |
| parser | Parser | `isSubString isSubChar isAsciiCode chompBase10 consumeBase consumeBase16 findSubString` | yes | 0 |
| regex | Regex | `fromStringWith contains findAtMost replaceAtMost splitAtMost never infinity` | yes (`fmn_regex.h` + overlay) | 0 |
| random | none | (effect manager on `Time.now`) | yes: `generate`, `independentSeed`, `float` run | 0 |
| time | Time | `now setInterval here getZoneName` | yes natively (`FmnOverlayTime`, libc `localtime`) | WASM: `here`/`getZoneName` need a host import, 30 C + 15 JS |
| url | Url | `percentEncode percentDecode` | **no** | 70 |
| virtual-dom | VirtualDom | `node nodeNS keyedNode keyedNodeNS text map lazy..lazy8 on style property attribute attributeNS mapAttribute noScript noOnOrFormAction noInnerHtmlOrFormAction noJavaScriptUri noJavaScriptOrHtmlUri noJavaScriptOrHtmlJson` (26) | **no** | 1500 to 2000 (WASM-DESIGN section 3) |
| html | VirtualDom | `node attribute property noJavaScriptUri noJavaScriptOrHtmlUri` | **no** | in virtual-dom |
| svg | VirtualDom | `nodeNS attributeNS attribute noJavaScriptUri` | **no** | in virtual-dom |
| browser | Browser | `element document application load reload go pushUrl replaceUrl withWindow call now rAF on decodeEvent doc window getViewport getViewportOf setViewport setViewportOf getElement visibilityInfo` (22) | **no** | 500 C + shim (in DOM-b/d) |
| browser | Debugger | `init open isOpen scroll scrollTo download upload messageToString unsafeCoerce` (`--debug` only) | **no** | 1200 (the Elm debugger UI); not proposed |
| http | Http | `toTask expect mapExpect emptyBody pair bytesToBlob toDataView toFormData` | **no** | 400 C + 200 JS |
| file | File | `decoder name size mime lastModified toString toBytes toUrl uploadOne uploadOneOrMore download downloadUrl` | **no** | 250 C + 150 JS |

Probe results (C): `Browser.element` counter: `Browser.element`, `VirtualDom.node/text/on`. Html with style, value, lazy, keyed:
adds `style property lazy keyedNode noScript`. Svg: `nodeNS attribute`. Http: `pair toTask emptyBody expect mapExpect`. Navigation,
Dom, Events: `load reload withWindow getViewport call now rAF on decodeEvent doc window`. File: `uploadOne toString download`.
Url: `percentDecode percentEncode`. Bytes: `getHostEndianness`. Compiled and ran: List (`map2/3`, `sortBy`, `sortWith`), Char,
Time (`here`, `getZoneName`, `every`, `now`), Random (`generate`, `pair`, `independentSeed`), Bytes encode/decode, Parser,
`Process.sleep`.

## 2. Coverage by the planned slices

| Missing | Covered by |
|---|---|
| async host binding (`fmn_host_start`/`fmn_wasm_complete`), ports as JSON, flags | W2 |
| raw vectors, host handle `Json.Value` node | W3 |
| VirtualDom nodes, facts, `text`, `nodeNS`, `attribute(NS)`, `style`, `property`, the `no*` security filters (about 40 lines), `toHtml` | DOM-a |
| diff, patch, rAF, `Browser.element` (and `sandbox`) | DOM-b |
| `on`, `map`, `mapAttribute`, `lazy..lazy8`, `keyedNode(NS)` | DOM-c |
| `document`, `application`, `pushUrl`, `replaceUrl`, `go`, `Browser.Events` (`on`, `rAF`, `now`, `visibilityInfo`), `Browser.Dom` (`getViewport*`, `setViewport*`, `getElement`, `call` for focus/blur) | DOM-d |
| Http (`toTask`, `expect`, `mapExpect`, bodies, `pair`, cancel through `Process.kill`, `track` progress) | WEB-http |

Not covered by any slice:

| Missing | Proposed slice | Size |
|---|---|---|
| `Browser.Navigation.load`, `reload` (page leave) | add to DOM-d, named explicitly (DOM-d lists navigation but not these two) | 30 lines, in DOM-d |
| `Url.percentEncode`, `percentDecode` | WEB-misc | 70 lines |
| `Bytes.getHostEndianness` | WEB-misc | 5 lines |
| `Time.here`, `getZoneName` on WASM (WASI has no time zone: today they would give UTC) | WEB-misc: one host import `fmn_host_zone` | 45 lines |
| elm/file (select, read as string/bytes/url, download) | WEB-file, after W2 and DOM-c (`File.decoder` reads an event's `files`, a host handle) | 1 session |
| `Http` on native C (a CLI program) | WEB-http-native: libcurl behind a build flag, or refused at compile time | 1 session, or a decision only |
| `Debugger` (`--debug`) | none: propose refusing `--debug` on C and WASM (a decision) | 0 |

WEB-misc as a whole: about 120 C lines, 20 JS lines, 0.5 session. Random seeds from time need nothing: `Random.generate` already
works through `Time.now`, which reads the WASI clock on WASM.

## 3. The ten playability programs

| # | Program | Still needs on C / WASM |
|---|---|---|
| 1 | `Browser.element` counter | DOM-a, DOM-b, DOM-c (`on`), W2 |
| 2 | `Browser.sandbox` list + input | as 1 (`property` for `value` in DOM-a) |
| 3 | `Http.get` + `Json.Decode` | as 1, plus WEB-http |
| 4 | `derive ... encode` | no kernel missing; derived `encode` generation (A4 work), not a web item |
| 5 | Vector + sized ints | nothing on C; on WASM nothing beyond W1 |
| 6 | Concurrent | nothing (ST mode only on WASM, WASM-DESIGN Q5) |
| 7 | worker FizzBuzz via port | nothing; WASM in a browser needs W2 for the port |
| 8 | worker, flags + input port | nothing on C; W2 in a browser |
| 9 | worker reading a file, exit code | IO slices (FileSystem, `Cli.exit`) natively; cannot run in a browser (section 4) |
| 10 | json + regex + time | nothing natively; WEB-misc for a correct `Time.here` on WASM |

## 4. Functions that cannot work in a browser on WASM

A browser program has no blocking call: every wait has to return to the shim's event loop (WASM-DESIGN section 1, no Asyncify).

| Function | Why | Rule |
|---|---|---|
| `Console` stdin reads (IO-D10 watched fd) | no stdin in a page | decided: refused at compile time in a browser program |
| `FileSystem` (IO-D5), synchronous by IO-D10 | no file system, and a blocking read cannot be made | proposed: refused at compile time, as stdin; elm/file is the browser route |
| `Cli.arguments`, `environment`, `exit` | no argv, environment or process | proposed: refused at compile time (`Cli.program` is not a browser program) |
| `Concurrent` M:N (T1c) | needs wasm threads and cross-origin isolation | decided: refused on `--target=wasm` (WASM-DESIGN Q5) |
| sync extern tasks that block (FFI-e1) | the engine stack cannot be suspended | proposed: refused unless the extern is declared async (W2 binding) |
| `Http` on WASI outside a browser | no host fetch in WASI preview 1 | proposed: refused on a WASI-only target |
| `Time.here`, `getZoneName` | WASI has no zone | works only with the WEB-misc host import |

Everything else (Debug.log to the console, `Process.sleep` and `Time.every` through the deadline protocol, `Random`, json, regex,
parser, bytes) works on WASM in a browser once W2 is in.

## 5. WEB-misc results (feat/web-misc, part A)

- `Url.percentEncode`, `percentDecode`: runtime/fmn_url.h (Firmiana.Mono.WebMisc), encodeURIComponent and decodeURIComponent on UTF-8;
  `Nothing` where JavaScript throws (a `%` without two hex digits, a stray continuation or a lead byte above 4, a bad continuation,
  overlong forms, surrogates, above U+10FFFF). JavaScript's throw on a lone surrogate cannot happen: Firmiana strings are valid UTF-8 (L9).
- `Bytes.getHostEndianness`: a binding that succeeds at once (as Elm's: the process yields), LE on x86_64 and wasm32; the binding kind
  is added to fmn_sched.h by a text patch only in programs that use it.
- `Time.here`, `getZoneName` already read the host zone natively (TZ, else /etc/localtime). Decision on the name: C returns the IANA
  name unchanged: TZ without a leading `:` (a path loses its prefix up to `zoneinfo/`), else the target of /etc/localtime after
  `zoneinfo/`, else `UTC`; `Etc/UTC` is `UTC` as under node. Node 21.5 (the Elm reference) gives ICU's legacy names for 145 renamed
  zones (`Europe/Kyiv` is `Europe/Kiev`, `Asia/Kolkata` is `Asia/Calcutta`), Firefox gives IANA names, and a path in TZ gives
  `undefined` under node. The name is host data, so it is not compared byte for byte; the tests use only zones whose names agree under
  node. The new name function is a text patch of fmn_sched.h in programs that call getZoneName (E2Time's C changes by that hunk).
- `--debug`: refused with `--output=NAME.c` (the Elm Debugger exists only for JavaScript and HTML output); for an executable, `.wasm`
  and `.mjs` it stays `-O0 -g` (DX0); `.html` and `.js` keep Elm's debug mode.
- Refusing FileSystem, Cli and stdin in a browser program is not done: the compiler does not know a browser `main` on C or WASM yet
  (there are no Browser kernels; such a program stops at the first missing kernel). It needs the program kind from `main`
  (`Browser.element` and the others, DOM-b) before the check can be written.
- Found on the way (Elm, not changed): elm0193 emits the literal `"\u{FFFF}"` as the broken pair `\uD7FF\uDFFF` (code points from
  U+FFFF up are split into surrogates), so `Url.percentEncode "\u{FFFF}"` throws a URIError under Elm.

## Summary

Web programs on C lack five kernel areas: VirtualDom (26 functions), Browser (22), Http (8), File (11), Url (2), plus
`Bytes.getHostEndianness` and, on WASM only, the time zone. W2, DOM-a to DOM-d and WEB-http cover VirtualDom, Browser and Http,
provided DOM-d names `load` and `reload`. Proposed extra slices: WEB-misc (Url, endianness, zone; 0.5 session) and WEB-file
(1 session). Three decisions are proposed: refuse `--debug`, refuse `FileSystem` and `Cli` in a browser program, and refuse or
build Http on native C.
