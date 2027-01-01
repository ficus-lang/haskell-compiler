// stdin: a JSON list of HTML fragments; stdout: the same list with every style attribute rewritten by jsdom's CSSOM (compare.py)
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const { JSDOM } = require(path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "dom", "node_modules", "jsdom"));

const out = JSON.parse(fs.readFileSync(0, "utf8")).map((html) => {
  const body = new JSDOM("<!DOCTYPE html><body></body>").window.document.body;
  body.innerHTML = html;
  for (const el of body.querySelectorAll("[style]")) {
    const text = el.getAttribute("style");
    el.removeAttribute("style");
    for (const decl of text.split(";")) {
      const i = decl.indexOf(":");
      if (i > 0) el.style.setProperty(decl.slice(0, i).trim(), decl.slice(i + 1).trim());
    }
  }
  return body.innerHTML.trim();
});
process.stdout.write(JSON.stringify(out));
