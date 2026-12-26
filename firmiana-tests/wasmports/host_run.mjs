// W2b: the host side of firmiana-tests/wasmports/host/src/W2bHost.fmn, through the shim (NAME.mjs) as a browser page would use it.
// Usage: node host_run.mjs <NAME.mjs> <scenario> [<other .wasm>]   (the other module: the FMN_STATS + FMN_DROP_ALL build of the same unit)
// stdout: the program's Debug.log lines and the host's events in order; stderr: what the program writes there (the FMN_STATS and
// FMN_DROP_ALL reports of app.stop()). Kinds: "echo-after" ("ms|text" or "ms|text|reject": answers text after ms, or rejects with it;
// on cancel it logs the cancel, answers anyway (the shim drops it) and then answers the stale token through app.debug, which the
// program ignores); "sync-try" (tries a synchronous answer, which the program refuses, then answers after ms).
import path from "node:path";
import { pathToFileURL } from "node:url";

const out = [];
let partial = "";
const stdout = (t) => {
  partial += t;
  let i;
  while ((i = partial.indexOf("\n")) >= 0) { out.push(partial.slice(0, i)); partial = partial.slice(i + 1); }
};
let errText = "";
const stderr = (t) => { errText += t; };
process.on("exit", () => {
  if (partial) out.push(partial);
  if (out.length) process.stdout.write(out.join("\n") + "\n");
  if (errText) process.stderr.write(errText);
});
const log = (t) => { if (partial) { out.push(partial); partial = ""; } out.push(t); };

const [mjs, scenario, wasm] = process.argv.slice(2);
const shim = await import(pathToFileURL(path.resolve(mjs)).href);
let app = null;
const tokens = [];

const hosts = {
  "echo-after": (req, { signal, token }) => new Promise((resolve, reject) => {
    const [ms, text, mode] = req.split("|");
    tokens.push(token);
    log(`host: start echo-after ${text} (token ${token})`);
    signal.addEventListener("abort", () => log(`host: cancel seen for ${text}`));
    if (text === "fresh") setTimeout(() => {                    // the token of the killed binding, its slot now reused by this one
      const f = app.debug.complete(tokens[0], 1, "stale");
      log(`host: stale answer to token ${tokens[0]}: ${f ? "refused " + f.code : "ignored (" + app.debug.ignored() + ")"}`);
    }, 0);
    setTimeout(() => {
      if (signal.aborted) {
        log(`host: late answer for ${text}`);
        try { const f = app.debug.complete(token, 1, text);
        log(`host: late answer through the export: ${f ? "refused " + f.code : "ignored (" + app.debug.ignored() + ")"}`); }
        catch (e) { log("host: late answer: " + e.message); }
      }
      if (mode === "reject") reject(new Error(text)); else resolve(text);
    }, Number(ms));
  }),
  "sync-try": (req, { token }) => {
    const f = app.debug.complete(token, 1, "now");
    log(`host: synchronous answer: ${f ? "refused " + f.code + " (" + f.text + ")" : "accepted"}`);
    const [ms, text] = req.split("|");
    return new Promise((resolve) => setTimeout(() => resolve(text), Number(ms)));
  },
};

app = await shim.init({ flags: scenario, env: process.env, stdout, stderr, hosts, wasm: wasm ? path.resolve(wasm) : undefined });
app.ports.done.subscribe((s) => {
  log(`done: ${s}`);
  // FIX-r2d (R2 #3): app.stop() inside the call (a subscriber) is refused by C; the shim stops when the call returns (-1 meanwhile)
  if (s === "stopin") { log(`stop inside: ${app.stop()}`); setTimeout(() => log(`stop again: ${app.stop()}`), 100); return; }
  setTimeout(() => {                                            // after the late answers (20 ms) of a cancelled binding
    const rc = app.stop();
    log(`stop: ${rc}`);
  }, 60);
});
