// flagsample.mjs PAGE.html -- sample flags of the program in Elm's compiled page (elm make without --optimize), made from Elm's
// own flags decoder, so that nothing our compiler says about the type is used. Prints one JSON line:
//   {"unit": true}             the flags type is ()
//   {"samples": [TEXT, ...]}   JSON texts that Elm's decoder accepts; a second one when the type holds a Json.Value
//   {"error": MESSAGE}
import fs from "node:fs";
import vm from "node:vm";

const html = fs.readFileSync(process.argv[2], "utf8");
const app = html.match(/\n\s*var app = Elm\.([\w.]+)\.init\(/);
const start = html.indexOf("(function(scope){"), RUN = "var result = A2(_Json_run, flagDecoder, _Json_wrap(args ? args['flags'] : undefined));";

function done(x) { process.stdout.write(JSON.stringify(x) + "\n"); process.exit(0); }

// inside the program's scope: the decoder and the kernel's primitive decoders (those that the program holds)
const CATCH = `throw globalThis.__found(flagDecoder, {
  run: _Json_runHelp,
  old: /case 14:/.test(String(_Json_runHelp)),
  int: typeof _Json_decodeInt === 'undefined' ? null : _Json_decodeInt.b,
  bool: typeof _Json_decodeBool === 'undefined' ? null : _Json_decodeBool.b,
  float: typeof _Json_decodeFloat === 'undefined' ? null : _Json_decodeFloat.b,
  string: typeof _Json_decodeString === 'undefined' ? null : _Json_decodeString.b,
  value: typeof _Json_decodeValue === 'undefined' ? null : _Json_decodeValue.b });`;

const ANY = Symbol("any");                              // the decoder takes anything here
const fill = (x) => x === ANY ? {} : Array.isArray(x) ? x.map(fill)
  : x !== null && typeof x === "object" ? Object.fromEntries(Object.entries(x).map(([k, v]) => [k, fill(v)])) : x;
function merge(a, b) {
  if (a === ANY) return b;
  if (b === ANY) return a;
  if (Array.isArray(a) && Array.isArray(b)) {
    const out = [];
    for (let i = 0; i < Math.max(a.length, b.length); i++) out[i] = merge(i in a ? a[i] : ANY, i in b ? b[i] : ANY);
    return out;
  }
  if (a && b && typeof a === "object" && typeof b === "object") {
    const out = { ...a };
    for (const [k, v] of Object.entries(b)) out[k] = k in out ? merge(out[k], v) : v;
    return out;
  }
  return a;
}

// elm/json 1.0.0 numbers its decoders otherwise: a tag of each to the one tag of the primitives, and the later versions'
const OLD = { 2: "int", 3: "bool", 4: "float", 5: "value", 6: "string" };
const OLD_TAG = { 0: 0, 1: 1, 7: 3, 8: 4, 9: 5, 10: 6, 11: 7, 12: 8, 13: 9, 14: 10, 15: 11 };

// one sample that decoder d accepts; `value` is put where the type is Json.Value
function gen(d, K, value, depth) {
  if (depth > 40) throw new Error("the decoder is too deep");
  const next = (x) => gen(x, K, value, depth + 1);
  const prim = K.old ? OLD[d.$] : d.$ === 2 ? ["int", "bool", "float", "string", "value"].find((n) => d.b === K[n]) || "unknown" : null;
  if (prim) {
    if (prim === "int") return 3;
    if (prim === "bool") return true;
    if (prim === "float") return 1.5;
    if (prim === "string") return "abc";
    if (prim === "value") { K.hasValue = true; return value; }
    throw new Error("an unknown primitive decoder");
  }
  switch (K.old ? OLD_TAG[d.$] : d.$) {
    case 0: return ANY;
    case 3: case 4: return [next(d.b)];
    case 5: return null;
    case 6: return { [d.d]: next(d.b) };
    case 7: { const a = []; for (let i = 0; i <= d.e; i++) a[i] = ANY; a[d.e] = next(d.b); return a; }
    case 8: return { k: next(d.b) };
    case 9: return d.g.map(next).reduce(merge, ANY);
    case 10: {
      const first = next(d.b), r = K.run(d.b, fill(first));
      if (r.$ !== "Ok") throw new Error("the sample of a part is refused");
      return merge(first, next(d.h(r.a)));
    }
    case 11: {                                          // Maybe is oneOf [null Nothing, map Just]: the Just first
      let last;
      const isNull = (x) => x.$ === (K.old ? 9 : 5);
      for (const g of [...d.g.filter((x) => !isNull(x)), ...d.g.filter(isNull)]) {
        try { return next(g); } catch (e) { last = e; }
      }
      throw last || new Error("oneOf with nothing");
    }
    default: throw new Error("a decoder that cannot be met (" + d.$ + ")");
  }
}

if (!app || start < 0 || start > app.index) done({ error: "not a page that starts a program" });
const script = html.slice(start, app.index);
if (script.split(RUN).length !== 2) done({ error: "no one place where the program decodes its flags" });
const FOUND = {};
const context = vm.createContext({ console: { log() {}, warn() {}, error() {} } });
context.__found = (decoder, K) => { FOUND.decoder = decoder; FOUND.K = K; return FOUND; };
try {
  vm.runInContext(script.replace(RUN, () => CATCH), context);
  let at = context.Elm;
  for (const part of app[1].split(".")) at = at[part];
  at.init({});
} catch (e) { if (e !== FOUND) done({ error: "Elm's program did not start: " + String(e).slice(0, 200) }); }
const { decoder, K } = FOUND;
if (!decoder) done({ error: "the program's start decodes no flags" });
if (decoder.$ === 0 && decoder.a && decoder.a.$ === "#0") done({ unit: true });
const samples = [], errors = [];
for (const value of [{}, null]) {
  try {
    const sample = fill(gen(decoder, K, value, 0));
    const r = K.run(decoder, sample);
    if (r.$ !== "Ok") throw new Error("Elm's decoder refuses " + JSON.stringify(sample));
    const text = JSON.stringify(sample);
    if (!samples.includes(text)) samples.push(text);
  } catch (e) { errors.push(String(e.message || e)); }
  if (!K.hasValue) break;
}
done(samples.length ? { samples } : { error: errors.join("; ") });
