// page.mjs MODULE.mjs MODULE.wasm LIMIT -- STOP-1: a WebAssembly module of the pages' kind reaches a limit: init must throw FmnExit with code 1,
// and the message must be on stderr. The module's text (its maximum memory) is prepared by run.py.
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
const [glue, wasm, limit] = process.argv.slice(2);
const { init } = await import(pathToFileURL(glue).href);
let out = "", err = "";
try {
  await init({ flags: limit, wasm: readFileSync(wasm), stdout: (t) => { out += t; }, stderr: (t) => { err += t; } });
  console.log(JSON.stringify({ code: 0, out, err }));
} catch (e) { console.log(JSON.stringify({ code: e.code ?? null, name: e.constructor.name, said: String(e), out, err })); }
