// sim.mjs (PG-2b): runs HistorySim.elm (compiled to JS by sim.sh) and prints, for each scenario, the snapshots kept.
//   node sim.mjs hist.js
import fs from "node:fs";
globalThis.self = globalThis;
new Function(fs.readFileSync(process.argv[2], "utf8")).call(globalThis);
const app = globalThis.Elm.HistorySim.init();
app.ports.out.subscribe((rs) => {
  let ok = true;
  for (const r of rs) {
    const fmt = (s) => (s < 120 ? s + " s" : s < 7200 ? Math.round(s / 60) + " min" : s < 172800 ? Math.round(s / 360) / 10 + " h" : Math.round(s / 8640) / 10 + " d");
    console.log(`${r.name}: ${r.saves} saves, at most ${r.most} kept; ages ${r.agesS.map(fmt).join(", ")}`);
    if (r.most > 20) ok = false;
  }
  process.exitCode = ok ? 0 : 1;
});
