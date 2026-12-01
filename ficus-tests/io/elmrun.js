// IO-a, IO-b: the node harness of the standalone runner's conventions (docs/IO-DESIGN.md IO-D4 items 1 to 3; runtime/fic_ports.h,
// runtime/fic_runner.h), for a compiled .elm worker (the JavaScript of elm0193 or of Ficus, unchanged).
//   node elmrun.js <compiled.js> [args...]
// The worker (the only module of Elm, or ELMRUN_MODULE) gets the args as its flags (a JSON list of strings; `()` flags accept
// anything). Each String sent on the port `output` is a line on stdout; a value sent on `exit` that is an integer ends the program
// with that code (its low 8 bits) at once, as the C runner does; a value on any other outgoing port is printed `<port>: <json>`.
// Elm's DEV mode warning (console.warn) is not printed.
const path = require("path");
const [, , file, ...args] = process.argv;
console.warn = () => {};
const mod = require(path.resolve(file));
const name = process.env.ELMRUN_MODULE || Object.keys(mod.Elm)[0];
const app = mod.Elm[name].init(process.env.FIC_NO_FLAGS === '1' ? undefined : { flags: args });     // FIC_NO_FLAGS=1: absent flags, as the C runner
for (const port of Object.keys(app.ports || {})) {
  const p = app.ports[port];
  if (!p.subscribe) continue;
  p.subscribe((v) => {
    if (port === "output" && typeof v === "string") process.stdout.write(v + "\n");
    else if (port === "exit" && Number.isInteger(v)) process.exit(v & 255);
    else process.stdout.write(port + ": " + JSON.stringify(v) + "\n");
  });
}
