// W2: the twin of effects3/ref/run3.js (and effects2/ref/run.js) for a Firmiana WASM reactor: drives NAME.mjs (the shim) exactly as
// run3.js drives Elm's compiled JS, so the output can be compared with the goldens that elm0193's JS run wrote
// (firmiana-tests/expected/e2_*.out, e3_*.out/.err/.code). The program's stdout (Debug.log) goes into the same ordered output.
// Flags: FMN_FLAGS or FMN_FLAGS_FILE (both: refused, as the C runner does). Modes: runner (FMN_PORTS_IN) or FMN_HOST_SCRIPT, as run3.js.
// Usage: node run_wasm.mjs <NAME.mjs>
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const out = [];
let partial = "";
const flush = () => {
  if (partial) { out.push(partial); partial = ""; }
  if (out.length) { process.stdout.write(out.join("\n") + "\n"); out.length = 0; }
};
const stdout = (t) => {
  partial += t;
  let i;
  while ((i = partial.indexOf("\n")) >= 0) { out.push(partial.slice(0, i)); partial = partial.slice(i + 1); }
};
let errText = "";
const stderr = (t) => { errText += t; };
process.on("exit", () => { flush(); if (errText) process.stderr.write(errText); });
const die = (msg) => { flush(); if (errText) { process.stderr.write(errText); errText = ""; } process.stderr.write(msg + "\n"); process.exit(1); };

const shim = await import(pathToFileURL(path.resolve(process.argv[2])).href);
process.on("uncaughtException", (e) => {
  if (e instanceof shim.FmnExit) { flush(); process.exit(e.code); }
  die(e.stack || String(e));
});

const ft = process.env.FMN_FLAGS, ff = process.env.FMN_FLAGS_FILE;
if (ft && ff) die("FMN_FLAGS and FMN_FLAGS_FILE are both set: give the flags in one of them");
const args = { env: process.env, stdout, stderr };
if (ft) args.flags = JSON.parse(ft);
else if (ff) args.flags = JSON.parse(fs.readFileSync(ff, "utf8"));
let app;
try { app = await shim.init(args); }
catch (e) { if (e instanceof shim.FmnExit) { flush(); process.exit(e.code); } die(e.message); }
const ports = app.ports || {};

const printers = {};
const printer = (p, label) => printers[label] || (printers[label] = (v) => out.push(p === "output" && typeof v === "string" ? v : label + ": " + JSON.stringify(v)));
const send = (p, v, runner) => {
  if (!ports[p] || !ports[p].send) { if (runner) die("there is no incoming port `" + p + "`"); out.push("send " + p + ": no such port"); return; }
  try { ports[p].send(v); }
  catch (e) {
    if (e instanceof shim.FmnExit) throw e;
    if (runner) die(e.message);
    out.push("send " + p + " failed:"); out.push(e.message.slice(e.message.indexOf("\n") + 1));
  }
};

if (process.env.FMN_HOST_SCRIPT) {
  for (const line of fs.readFileSync(process.env.FMN_HOST_SCRIPT, "utf8").split("\n")) {
    if (!line.trim() || line.startsWith("#")) continue;
    const w = line.split(" ");
    const [cmd, p] = w;
    const has = ports[p] && ports[p].subscribe;
    if (cmd === "send") { send(p, JSON.parse(w.slice(2).join(" ")), false); continue; }
    if (!has) { out.push(cmd + " " + p + ": no such port"); continue; }
    if (cmd === "sub") ports[p].subscribe(printer(p, p));
    else if (cmd === "sub2") ports[p].subscribe(printer(p, p + "#2"));
    else if (cmd === "unsub") ports[p].unsubscribe(printer(p, p));
    else if (cmd === "unsub2") ports[p].unsubscribe(printer(p, p + "#2"));
    else if (cmd === "echo") {
      const q = w[2], k = Number(w[3]);
      ports[p].subscribe((v) => { out.push("echo " + p + ": " + JSON.stringify(v)); if (v < k) send(q, v + 100, false); });
    } else if (cmd === "once") {
      const f = (v) => { out.push("once " + p + ": " + JSON.stringify(v)); ports[p].unsubscribe(f); };
      ports[p].subscribe(f);
    } else if (cmd === "adder") {
      let done = false;
      ports[p].subscribe((v) => { out.push("adder " + p + ": " + JSON.stringify(v)); if (!done) { done = true; ports[p].subscribe(printer(p, p + "#2")); } });
    } else die("unknown command: " + line);
  }
} else {
  for (const name of Object.keys(ports).sort()) if (ports[name].subscribe) ports[name].subscribe(printer(name, name));
  if (process.env.FMN_PORTS_IN) {
    for (const line of fs.readFileSync(process.env.FMN_PORTS_IN, "utf8").split("\n")) {
      if (!line.trim()) continue;
      const i = line.indexOf(" ");
      send(line.slice(0, i), JSON.parse(line.slice(i + 1)), true);
    }
  }
}
