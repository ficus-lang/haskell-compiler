// DOM-a (docs/DOM-DESIGN.md): render an Elm static view in jsdom and print document.body.innerHTML.
//   node render.js <elm.js> <Module.Name>
// The page is <body><div id="root"></div></body>; Elm's init replaces the div with the view, so the body's innerHTML is the
// HTML of the view (what the C build's toHtml prints). jsdom is pinned in package.json (WASM-DESIGN Q4).
'use strict';
const fs = require('fs');
const path = require('path');
const { JSDOM } = require(path.join(__dirname, 'node_modules', 'jsdom'));

const dom = new JSDOM('<!DOCTYPE html><html><head></head><body><div id="root"></div></body></html>', { runScripts: 'outside-only' });
const w = dom.window;
w.eval(fs.readFileSync(process.argv[2], 'utf8'));
const mod = process.argv[3].split('.').reduce((o, k) => o[k], w.Elm);
mod.init({ node: w.document.getElementById('root') });
process.stdout.write(w.document.body.innerHTML + '\n');
