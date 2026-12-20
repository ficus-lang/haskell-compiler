// packages.mjs (PG-5): Add and Remove of the online page, which has no solver: elm.json edited from the package list (packages.json,
// format 1; docs/notes/PG-5.md). `releases` holds, for each package the page can compile, its one version and what it needs.
// `ficus playground` uses the compiler's own install instead (Playground.hs).
const sorted = (o) => Object.fromEntries(Object.keys(o).sort().map((k) => [k, o[k]]));
const no = (text) => ({ ok: false, text });

function read(text) {
  let j;
  try { j = JSON.parse(text); } catch (e) { return no("The project file is not valid JSON: " + e.message); }
  const d = j && j.dependencies, t = (j && j["test-dependencies"]) || {};
  if (!j || j.type !== "application" || !d || !d.direct || !d.indirect) return no("This page changes the packages of an application's elm.json only.");
  return { ok: true, j, direct: { ...d.direct }, indirect: { ...d.indirect }, test: { ...(t.direct || {}) }, testIndirect: { ...(t.indirect || {}) } };
}

function written(p) {
  p.j.dependencies = { direct: sorted(p.direct), indirect: sorted(p.indirect) };
  p.j["test-dependencies"] = { direct: sorted(p.test), indirect: sorted(p.testIndirect) };
  return { ok: true, config: JSON.stringify(p.j, null, 4) + "\n" };
}

export function addPackage(text, name, list) {
  const p = read(text);
  if (!p.ok) return p;
  if (name in p.direct) return no(name + " is in the project already.");
  const release = list.releases[name];
  if (!release) return no("This page cannot add " + name + ": use the local playground (ficus playground).");
  let version = release.version;
  for (const from of [p.indirect, p.test, p.testIndirect]) if (name in from) { version = from[name]; delete from[name]; }
  p.direct[name] = version;
  const pending = [...release.deps], seen = new Set();
  while (pending.length) {
    const dep = pending.shift();
    if (seen.has(dep)) continue;
    seen.add(dep);
    const r = list.releases[dep];
    if (!(dep in p.direct) && !(dep in p.indirect)) {
      if (dep in p.testIndirect) { p.indirect[dep] = p.testIndirect[dep]; delete p.testIndirect[dep]; }
      else if (!(dep in p.test)) {
        if (!r) return no("The package list does not say which version of " + dep + " " + name + " needs.");
        p.indirect[dep] = r.version;
      }
    }
    if (r) pending.push(...r.deps);
  }
  return written(p);
}

// Remove: the direct dependency goes; what nothing else needs goes with it (but elm/json stays: the compiler wants it in every
// application). When the list does not say what a remaining package
// needs, nothing is pruned (the removed one becomes indirect): an elm.json with more than it needs still builds.
export function removePackage(text, name, list) {
  const p = read(text);
  if (!p.ok) return p;
  if (name === "elm/core") return no("I did not remove elm/core: every project needs it.");
  if (!(name in p.direct)) return no("I did not remove " + name + ": it is not a direct dependency of this project.");
  const all = { ...p.testIndirect, ...p.indirect, ...p.test, ...p.direct };
  delete p.direct[name];
  let known = true;
  const reach = (roots) => {
    const seen = new Set(), pending = [...roots];
    while (pending.length) {
      const x = pending.shift();
      if (seen.has(x)) continue;
      seen.add(x);
      if (list.releases[x] && list.releases[x].version === all[x]) pending.push(...list.releases[x].deps);
      else known = false;
    }
    return seen;
  };
  const fromDirect = reach([...Object.keys(p.direct), ...("elm/json" in all ? ["elm/json"] : [])]), fromTest = reach(Object.keys(p.test));
  if (!known) { p.indirect[name] = all[name]; return written(p); }
  const indirect = {}, testIndirect = {};
  for (const x of fromDirect) if (!(x in p.direct) && !(x in p.test) && x in all) indirect[x] = all[x];
  for (const x of fromTest) if (!(x in p.direct) && !(x in p.test) && !(x in indirect) && x in all) testIndirect[x] = all[x];
  p.indirect = indirect;
  p.testIndirect = testIndirect;
  return written(p);
}
