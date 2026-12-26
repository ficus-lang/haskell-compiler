// IO-a, IO-b: the node harness of the standalone runner's conventions (docs/IO-DESIGN.md IO-D4 items 1 to 3; runtime/fmn_ports.h,
// runtime/fmn_runner.h), for a compiled .elm worker (the JavaScript of elm0193 or of Firmiana, unchanged).
//   node elmrun.js <compiled.js> [args...]
// The worker (the only module of Elm, or ELMRUN_MODULE) gets the args as its flags (a JSON list of strings; `()` flags accept
// anything). Each String sent on the port `output` is a line on stdout; a value sent on `exit` that is an integer ends the program
// with that code (its low 8 bits) at once, as the C runner does; a value on any other outgoing port is printed `<port>: <json>`.
// Elm's DEV mode warning (console.warn) is not printed.
// IO-c (item 4): with an incoming port `input` and no FMN_PORTS_IN, each line of stdin is sent on it (without `\n` and one `\r`
// before it; a last line without `\n` too); the lines are split on bytes, then decoded (invalid UTF-8 becomes U+FFFD), as the C runner.
const path = require("path");
const [, , file, ...args] = process.argv;
console.warn = () => {};
const mod = require(path.resolve(file));
const name = process.env.ELMRUN_MODULE || Object.keys(mod.Elm)[0];
const app = mod.Elm[name].init(process.env.FMN_NO_FLAGS === '1' ? undefined : { flags: args });     // FMN_NO_FLAGS=1: absent flags, as the C runner
for (const port of Object.keys(app.ports || {})) {
  const p = app.ports[port];
  if (!p.subscribe) continue;
  p.subscribe((v) => {
    if (port === "output" && typeof v === "string") process.stdout.write(v + "\n");
    else if (port === "exit" && Number.isInteger(v)) process.exit(v & 255);
    else process.stdout.write(port + ": " + JSON.stringify(v) + "\n");
  });
}
if (app.ports && app.ports.input && app.ports.input.send && !process.env.FMN_PORTS_IN) {
  let pending = Buffer.alloc(0);
  const send = (b) => {
    if (b.length > 0 && b[b.length - 1] === 13) b = b.subarray(0, b.length - 1);
    app.ports.input.send(b.toString("utf8"));
  };
  process.stdin.on("data", (chunk) => {
    let buf = Buffer.concat([pending, chunk]), from = 0, i;
    while ((i = buf.indexOf(10, from)) >= 0) { send(buf.subarray(from, i)); from = i + 1; }
    pending = buf.subarray(from);
  });
  process.stdin.on("end", () => { if (pending.length > 0) send(pending); });
}
