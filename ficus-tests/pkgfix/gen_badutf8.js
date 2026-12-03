// writes expected/BadUtf8.out from node's TextDecoder (WHATWG), not from Elm: node ficus-tests/pkgfix/gen_badutf8.js
const fs = require("fs"), path = require("path");
const td = new TextDecoder("utf-8", { ignoreBOM: true });
const cps = (bytes) => Array.from(td.decode(Uint8Array.from(bytes)), (c) => c.codePointAt(0));
const src = fs.readFileSync(path.join(__dirname, "src", "BadUtf8.fic"), "utf8");
const out = [];
for (const m of src.matchAll(/\( "([^"]+)", \[([^\]]*)\] \)/g))
  out.push(`${m[1]}: Just [${cps(m[2].split(",").filter((x) => x.trim()).map(Number)).join(",")}]`);
const alphabet = JSON.parse(src.match(/alphabet =\n    (\[[^\]]*\])/)[1]);
for (const a of alphabet) {
  let h = 0;
  for (const b of alphabet) for (const c of alphabet) for (const d of alphabet) {
    for (const x of cps([a, b, c, d])) h = (h * 31 + x) % 1000000007;
    h = (h * 31 + 7) % 1000000007;
  }
  out.push(`sweep ${a}: ${h}`);
}
out.push(`offset: Just ([${cps([226, 130]).join(",")}],65)`);
out.push("short: Nothing");
fs.writeFileSync(path.join(__dirname, "expected", "BadUtf8.out"), out.join("\n") + "\n");
