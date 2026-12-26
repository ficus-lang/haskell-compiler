// versions.mjs (PG-6): an elm.json that names another version of a curated package. The online page has one version of each
// (packages.json, `releases`), so it offers to switch when that fixes the whole file: every other version is of a package the list
// has, with the same major number. Anything else (a package the page does not have, another major) keeps the refusal.
const SECTIONS = [["dependencies", "direct"], ["dependencies", "indirect"], ["test-dependencies", "direct"], ["test-dependencies", "indirect"]];
const major = (v) => String(v).split(".")[0];
const release = (list, name) => (Object.hasOwn(list.releases, name) ? list.releases[name] : null);
const sorted = (o) => Object.fromEntries(Object.keys(o).sort().map((k) => [k, o[k]]));

// the file's four lists, or null when it is not an application's elm.json
function read(text) {
  let j;
  try { j = JSON.parse(text); } catch (e) { return null; }
  if (!j || j.type !== "application" || !j.dependencies || !j.dependencies.direct || !j.dependencies.indirect) return null;
  return { j, lists: SECTIONS.map(([a, b]) => ({ ...((j[a] || {})[b] || {}) })) };
}

// [{name, from, to}], empty when there is nothing to offer
export function versionOffer(text, list) {
  const p = read(text);
  if (!p) return [];
  const offer = [];
  for (const section of p.lists)
    for (const [name, from] of Object.entries(section)) {
      const r = release(list, name);
      if (!r || typeof from !== "string") return [];
      if (r.version === from) continue;
      if (major(r.version) !== major(from)) return [];
      offer.push({ name, from, to: r.version });
    }
  return offer;
}

// the elm.json with the offered versions, and what a switched release needs that the file does not name yet
export function switchVersions(text, list) {
  const offer = versionOffer(text, list);
  if (!offer.length) return { ok: false, text: "There is no other version this page could switch to." };
  const p = read(text), [direct, indirect, test, testIndirect] = p.lists;
  const to = new Map(offer.map((o) => [o.name, o.to]));
  for (const section of p.lists) for (const name of Object.keys(section)) if (to.has(name)) section[name] = to.get(name);
  const fill = (roots, into) => {
    const pending = roots.flatMap((n) => release(list, n).deps), seen = new Set();
    while (pending.length) {
      const dep = pending.shift();
      if (seen.has(dep)) continue;
      seen.add(dep);
      const r = release(list, dep);
      if (!r) continue;
      pending.push(...r.deps);
      if (dep in direct || dep in indirect) continue;
      if (into === indirect) {
        if (dep in testIndirect) { indirect[dep] = testIndirect[dep]; delete testIndirect[dep]; }
        else if (!(dep in test)) indirect[dep] = r.version;
      } else if (!(dep in test) && !(dep in testIndirect)) testIndirect[dep] = r.version;
    }
  };
  fill(Object.keys(direct).concat(Object.keys(indirect)).filter((n) => to.has(n)), indirect);
  fill(Object.keys(test).concat(Object.keys(testIndirect)).filter((n) => to.has(n)), testIndirect);
  p.j.dependencies = { direct: sorted(direct), indirect: sorted(indirect) };
  p.j["test-dependencies"] = { direct: sorted(test), indirect: sorted(testIndirect) };
  return { ok: true, config: JSON.stringify(p.j, null, 4) + "\n" };
}
