# GUI-R2 and GUI-R3a: what the GUI host must provide

For the GUI planner. Compiler branch `feat/gui-r3a`; spec: gui-host `docs/GUI-E-DESIGN.md`, sections 1 to 3. Read against gui-host
`gui-e3`: nothing there has to change, except where marked **Open**.

`Ficus.Host` (`.fic` only) has `Error(..)`, `call`, `toError` and `errorToString`, as in section 1. `call service request` fails with
the raw text. Not there yet: `Ficus.Host.Dialog`, `Ficus.Host.File` (R3b), and `"allow"` checked by make (R3c).

## Pages (WASM and JavaScript)

- Define `globalThis.ficusHosts` before the page's scripts run. The WASM pages pass it to `init` once, as `hosts`; JavaScript output
  reads it at every call.
- A service counts only when `Object.prototype.hasOwnProperty.call(ficusHosts, NAME)` is true. Otherwise the call fails with
  `no-host: NAME` without asking the host. So the Proxy must report every name; `bad-request: unknown service NAME` is the host's.
- `ficusHosts[NAME](request, {signal, token})` returns the answer or a Promise of it. A string is passed on as it is; any other value
  as its JSON. `token` only tells calls apart.
- To refuse, reject with `new Error("CODE: text")`.
- `Process.kill` aborts `signal`. A later answer is dropped, so it does no harm.
- **Open:** the README promises `ficusHosts` on WASM pages. Packed JavaScript pages need it too.

## Native programs

- The `host_start` hook must not be NULL: without it a call waits for ever.
- Answer later, never from inside the hook, with `fic_rx_complete(token, 1, text, n)`, or `0` and `CODE: text`.
- `host_cancel(token)` comes for a kill, and at `fic_rx_stop` for each pending call. An answer to a dead token is ignored.
- After a stop and a new start the first token is 65536 again (tested), so the epoch check is needed.

## Errors

`toError` splits at the first `": "`. `no-host`, `not-allowed`, `bad-request` and `failed` give `NoHost`, `NotAllowed`, `BadRequest` and
`Failed` with the rest of the text. Anything else is `Failed` with the whole text. After `not-allowed: ` send only the service's name:
`errorToString` puts it in a sentence.

## Without a GUI host

An ordinary browser, a native executable, node and a WASM command under wasmtime all fail with `no-host: NAME`, and the program goes on.

## Tests to reuse

`ficus-tests/wasmports/hostapi` (program and mock host) and `ficus-tests/hostrx/src/RxHost.fic`. The native tests use a scripted host;
no test here has run with the real one. The test-only `FicusWasmHostTest.hostTask` still works, so your SecTask cases can move to
`Ficus.Host.call` when you like.
