// files.mjs (PG-2b): Download a project as a .zip, and Open a .zip or .elm/.fmn files as a new project.
// The zip is the project as a folder that builds with the Firmiana compiler unchanged (`fmn make src/Main.elm`):
//   elm.json   the playground's own (bundle/elm.json: the packages the playground has)
//   src/PATH   every module of the project
// Opening reads such a zip (also with one folder around it, as GitHub and most zip tools make it), using the first
// source directory of its elm.json (default src), or any .elm/.fmn files when there is no elm.json.
import { zip, unzip } from "./zip.mjs";

const enc = new TextEncoder(), dec = new TextDecoder("utf-8", { fatal: true });
const isModule = (n) => /\.(elm|fmn)$/.test(n);

export function zipName(project) {
  return (project.name.normalize("NFKD").replace(/[^A-Za-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "") || "project") + ".zip";
}

export async function projectZip(project, projectFile, fileName = "elm.json") {
  const files = [{ name: fileName, data: enc.encode(projectFile) }];
  for (const m of [...project.modules].sort((a, b) => a.path.localeCompare(b.path))) files.push({ name: "src/" + m.path, data: enc.encode(m.source) });
  return zip(files, { date: new Date(project.updated || Date.now()) });
}

export function download(name, bytes, type = "application/zip") {
  const url = URL.createObjectURL(new Blob([bytes], { type }));
  const a = document.createElement("a");
  a.href = url; a.download = name; a.style.display = "none";
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}

const text = (name, data) => { try { return dec.decode(data).replace(/^\uFEFF/, ""); } catch (e) { throw new Error(name + " is not UTF-8 text"); } };

// the modules of an unpacked zip: [{path, source}] (path relative to the source directory)
export function modulesOfZip(entries) {
  const byName = new Map(entries.map((e) => [e.name, e]));
  const elmJsons = entries.map((e) => e.name).filter((n) => n === "elm.json" || n.endsWith("/elm.json")).sort((a, b) => a.length - b.length);
  let prefix = "";
  if (elmJsons.length) {
    const root = elmJsons[0].slice(0, -"elm.json".length);
    let dir = "src";
    try { const j = JSON.parse(text(elmJsons[0], byName.get(elmJsons[0]).data)); if (j["source-directories"] && j["source-directories"][0]) dir = j["source-directories"][0]; } catch (e) {}
    prefix = root + dir.replace(/^\.\//, "").replace(/\/?$/, "/");
  } else {
    const src = entries.map((e) => e.name).find((n) => isModule(n) && (n.startsWith("src/") || n.includes("/src/")));
    if (src) prefix = src.startsWith("src/") ? "src/" : src.slice(0, src.indexOf("/src/") + 5);
  }
  return entries.filter((e) => e.name.startsWith(prefix) && isModule(e.name) && !e.name.includes("/elm-stuff/"))
    .map((e) => ({ path: e.name.slice(prefix.length), source: text(e.name, e.data) }))
    .sort((a, b) => a.path.localeCompare(b.path));
}

// PG-5: the text of the zip's elm.json (the one that modulesOfZip goes by), or null
export function configOfZip(entries) {
  const found = entries.filter((e) => e.name === "elm.json" || e.name.endsWith("/elm.json")).sort((a, b) => a.name.length - b.name.length)[0];
  return found ? text(found.name, found.data) : null;
}

// {name, modules} of the files picked in an <input type=file>
export async function openFiles(fileList) {
  const files = [...fileList];
  if (!files.length) throw new Error("no file");
  const modules = [];
  let name = null, config = null;
  for (const f of files) {
    const data = new Uint8Array(await f.arrayBuffer());
    if (/\.zip$/i.test(f.name)) {
      const entries = await unzip(data), ms = modulesOfZip(entries);
      config = config || configOfZip(entries);
      if (!ms.length) throw new Error(f.name + " holds no .elm or .fmn module");
      modules.push(...ms);
      name = name || f.name.replace(/\.zip$/i, "");
    } else if (isModule(f.name)) {
      modules.push({ path: f.name, source: text(f.name, data) });
      name = name || f.name.replace(/\.(elm|fmn)$/, "");
    } else throw new Error(f.name + ": open a .zip, .elm or .fmn file");
  }
  const seen = new Set();
  for (const m of modules) { if (seen.has(m.path)) throw new Error("two files are called " + m.path); seen.add(m.path); }
  return { name, modules, ...(config ? { config } : {}) };
}
