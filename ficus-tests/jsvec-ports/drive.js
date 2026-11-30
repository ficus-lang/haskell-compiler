// JS-c3 port harness driver: node drive.js <compiled program .js> <cases.json>
//
// Loads the program (built to JavaScript without --optimize), checks the outputs of `init`, then sends each case's input to its port
// and compares what comes out (deep equality that includes the typed array constructor) or the decode error, rendered from the Error
// value as `<path>: <message>` (Elm's errorToString cannot print a BigInt). A case with `twin` also sends a plain-Array input to that
// List port and requires the same error. Prints one line per failing case and a summary `jsvec-ports: N cases, M failed`.
//
// The cases are data (cases.json, encoding below) so that another driver can run them against the WASM build.
//   {"$t": "Uint8Array", "v": [..]}  a typed array (BigInt elements as strings);  {"$n": "123"}  a BigInt;  {"$f": "Infinity"}  a
//   Number JSON has no literal for

'use strict';
const fs = require('fs');

function decodeSpec(x) {
  if (Array.isArray(x)) return x.map(decodeSpec);
  if (x !== null && typeof x === 'object') {
    if ('$t' in x) {
      const T = globalThis[x.$t];
      const big = x.$t.startsWith('Big');
      return T.from(x.v.map(e => big ? BigInt(e) : decodeSpec(e)));
    }
    if ('$n' in x) return BigInt(x.$n);
    if ('$f' in x) return Number(x.$f);
    const o = {};
    for (const k of Object.keys(x)) o[k] = decodeSpec(x[k]);
    return o;
  }
  return x;
}

function show(x) {
  if (typeof x === 'bigint') return x + 'n';
  if (ArrayBuffer.isView(x)) return x.constructor.name + '[' + Array.from(x, show).join(',') + ']';
  if (Array.isArray(x)) return '[' + x.map(show).join(',') + ']';
  if (x !== null && typeof x === 'object') return '{' + Object.keys(x).sort().map(k => k + ':' + show(x[k])).join(',') + '}';
  return Object.is(x, -0) ? '-0' : typeof x === 'number' ? String(x) : JSON.stringify(x);
}

function equal(a, b) {
  if (typeof a !== typeof b) return false;
  if (a === null || b === null || typeof a !== 'object') return Object.is(a, b);
  if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false;
  if (ArrayBuffer.isView(a) || Array.isArray(a)) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) if (!equal(a[i], b[i])) return false;
    return true;
  }
  const ka = Object.keys(a).sort(), kb = Object.keys(b).sort();
  return equal(ka, kb) && ka.every(k => equal(a[k], b[k]));
}

// an Elm Json.Decode.Error (dev mode constructors) as `<path>: <message>`
function renderError(e, path) {
  path = path || 'json';
  switch (e.$) {
    case 'Field': return renderError(e.b, path + (/^[a-zA-Z_][a-zA-Z0-9_]*$/.test(e.a) ? '.' + e.a : "['" + e.a + "']"));
    case 'Index': return renderError(e.b, path + '[' + e.a + ']');
    case 'OneOf': {
      const xs = [];
      for (let l = e.a; l.$ === '::'; l = l.b) xs.push(l.a);
      return xs.length === 1 ? renderError(xs[0], path) : path + ': oneOf(' + xs.map(x => renderError(x, path)).join(' | ') + ')';
    }
    case 'Failure': return path + ': ' + e.a;
    default: return path + ': ?' + JSON.stringify(e);
  }
}

function load(file) {
  const marker = "'`:\\n' + problem)";
  const code = fs.readFileSync(file, 'utf8');
  if (!code.includes(marker)) throw new Error('drive.js: the port crash text of elm/core was not found (built with --optimize?)');
  globalThis.__ficErr = problem => '\u0001' + renderError(problem) + '\u0001';
  const scope = {};
  (function() { eval(code.replace(marker, "'`:\\n' + globalThis.__ficErr(problem))")); }).call(scope);
  return scope.Elm.Main.init();
}

const tick = () => new Promise(r => setTimeout(r, 2));

async function main() {
  const app = load(process.argv[2]);
  const spec = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
  let outs = [];
  for (const name of Object.keys(app.ports)) {
    if (app.ports[name].subscribe) app.ports[name].subscribe(v => outs.push({ port: name, value: v }));
  }
  const send = (port, input) => {
    try { app.ports[port].send(input); return null; }
    catch (e) {
      const m = /\u0001([\s\S]*)\u0001/.exec(e.message);
      return m ? m[1] : 'exception: ' + e.message;
    }
  };
  let failed = 0, total = 0;
  const fail = (id, why) => { failed++; console.log('FAIL ' + id + ': ' + why); };

  await tick(); await tick();
  total++;
  // Elm sends a batch port by port: the order holds within each port only
  const byPort = xs => { const m = {}; for (const o of xs) (m[o.port] = m[o.port] || []).push(o.value); return m; };
  const want = byPort(spec.init.map(o => ({ port: o.port, value: decodeSpec(o.value) }))), have = byPort(outs);
  if (!equal(Object.keys(want).sort(), Object.keys(have).sort()) || !Object.keys(want).every(p => equal(want[p], have[p]))) {
    fail('init', 'got ' + outs.map(o => o.port + ' ' + show(o.value)).join('; '));
  }
  outs = [];

  for (const c of spec.cases) {
    total++;
    const input = decodeSpec(c.input);
    const err = send(c.port, input);
    await tick();
    const got = outs; outs = [];
    if ('error' in c) {
      if (err !== c.error) { fail(c.id, 'error ' + JSON.stringify(err) + ', expected ' + JSON.stringify(c.error)); continue; }
      if (got.length) { fail(c.id, 'output after an error'); continue; }
      if (c.twin) {
        const terr = send(c.twin, input);
        await tick(); outs = [];
        if (terr !== c.error) fail(c.id, 'twin ' + c.twin + ' gives ' + JSON.stringify(terr));
      }
    } else {
      const w = decodeSpec(c.out.value);
      if (err !== null) fail(c.id, 'refused: ' + err);
      else if (got.length !== 1 || got[0].port !== c.out.port || !equal(got[0].value, w)) {
        fail(c.id, 'got ' + got.map(o => o.port + ' ' + show(o.value)).join('; ') + ', expected ' + c.out.port + ' ' + show(w));
      }
    }
  }
  console.log('jsvec-ports: ' + total + ' cases, ' + failed + ' failed');
  process.exitCode = failed ? 1 : 0;
}

main();
