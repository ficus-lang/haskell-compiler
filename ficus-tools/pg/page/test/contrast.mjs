// contrast.mjs (PG-4): WCAG AA (4.5:1) for the page's text colours in both themes, from the variables of ../style.css and the
// editor's tables (../editor/palettes.mjs). The browser test (pg_theme_test.mjs) also measures the text it renders.
//   node contrast.mjs          prints the lowest ratios; exit 1 when a pair is below 4.5
import fs from "node:fs";
import { PALETTES } from "../editor/palettes.mjs";

const css = fs.readFileSync(new URL("../style.css", import.meta.url), "utf8");
const vars = (sel) => {
  const body = css.slice(css.indexOf("\n" + sel + " {")).split("}")[0];
  return Object.fromEntries([...body.matchAll(/--([a-z-]+): (#[0-9a-f]{6});/g)].map((m) => [m[1], m[2]]));
};
const lum = (hex) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };

const REPORT = ["c-red", "c-green", "c-yellow", "c-cyan", "c-blue", "c-magenta", "c-black", "c-white"];
const PAIRS = [   // foreground, the backgrounds it is drawn on
  ["text", ["page", "surface", "console", "pre", "panel", "tab", "row-hover", "on", "hover", "control"]],
  ["bar-text", ["bar"]], ["control-text", ["control", "button", "danger"]],
  ["muted", ["surface", "row-hover", "on", "tab", "panel", "status"]],
  ["heading", ["surface", "hover"]], ["error", ["surface", "console", "control", "hover"]],
  ["status-text", ["status"]], ["banner-text", ["banner"]], ["notice-text", ["notice"]], ["label", ["surface", "row-hover", "on"]],
  ...REPORT.map((c) => [c, ["surface", "console", "hover"]]),
];

let failed = 0;
for (const [theme, sel] of [["light", ":root"], ["dark", ':root[data-theme="dark"]']]) {
  const v = vars(sel), all = [];
  for (const [fg, bgs] of PAIRS) for (const bg of bgs) {
    if (!v[fg] || !v[bg]) throw new Error("no variable " + fg + " or " + bg + " in " + sel);
    all.push({ r: ratio(v[fg], v[bg]), what: fg + " on " + bg });
  }
  const p = PALETTES[theme];
  for (const k of ["text", "meta", "keyword", "atom", "number", "string", "special", "definition", "local", "type", "class", "comment", "invalid"])
    for (const bg of ["background", "activeLine", "selection"]) all.push({ r: ratio(p[k], p[bg]), what: "editor " + k + " on " + bg, soft: bg === "selection" });
  for (const bg of ["gutter", "activeGutter"]) all.push({ r: ratio(p.gutterText, p[bg]), what: "editor gutterText on " + bg });
  const hard = all.filter((x) => !x.soft).sort((a, b) => a.r - b.r), sel_ = all.filter((x) => x.soft).sort((a, b) => a.r - b.r);
  const bad = hard.filter((x) => x.r < 4.5);
  failed += bad.length;
  for (const x of bad) console.log("FAIL " + theme + ": " + x.what + " " + x.r.toFixed(2));
  console.log(theme + ": " + hard.length + " pairs, " + bad.length + " below 4.5; lowest " + hard[0].r.toFixed(2) + " (" + hard[0].what +
              "); in a selection, lowest " + sel_[0].r.toFixed(2) + " (" + sel_[0].what + ")");
}
process.exit(failed ? 1 : 0);
