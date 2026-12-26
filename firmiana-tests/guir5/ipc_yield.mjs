// GUI-R4f2 (3): fmn_transport_ipc.js answers the host's ["y"] (fmn_rx_out_yield) with call(["cont"]), after the "o" before it was
// given to the port's subscriber (whose send goes first). A fake firmianaChannel records the page's items.
//   node ipc_yield.mjs RUNTIME/fmn_transport_ipc.js   -> prints the recorded items as JSON
import fs from "node:fs";
const fmnProgram = new Function(fs.readFileSync(process.argv[2], "utf-8") + "\nreturn fmnProgram;")();
const log = [];
const ch = {
  kind: "element",
  post: (it) => log.push(["post", ...it]),
  call: (it) => { log.push(["call", ...it]); return { b: [] }; },
  decode: () => ({ f: 0 }),
};
const page = {
  href: () => "http://localhost/",
  portOut: (port, json) => { log.push(["out", port, json]); prog.sender(2, "back", null)("echo " + JSON.parse(json)); },
};
const prog = await fmnProgram({ channel: ch }, page, { warn: (t) => log.push(["warn", t]) });
prog.start("null", false);
ch.onbatch([["i", "element", "[[1,\"out\",1],[2,\"back\",0]]"]]);
await prog.ready;
prog.ports();
await new Promise((r) => setTimeout(r, 0));
ch.onbatch([["o", 1, "\"a\""], ["y"], ["o", 1, "\"b\""]]);
process.stdout.write(JSON.stringify(log) + "\n");
