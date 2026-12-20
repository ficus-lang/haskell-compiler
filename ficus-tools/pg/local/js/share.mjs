// share.mjs (PG-2, projects PG-2b): a program in the URL fragment, no server. DATA = base64url (no padding) of text compressed
// with deflate-raw (CompressionStream: Chrome 103+, Firefox 113+, Safari 16.4+).
//   #elm=DATA or #fic=DATA   a project of one module, src/Main.elm or src/Main.fic (DATA its source; PG-2's links)
//   #p=DATA                  any project: DATA the JSON {"name": NAME, "modules": [[PATH, SOURCE], ...]}, and (PG-5) "config": the
//                            project's elm.json when it is not the playground's own

async function pipe(bytes, stream) {
  return new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());
}

function toBase64url(bytes) {
  let s = "";
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function fromBase64url(text) {
  const s = atob(text.replace(/-/g, "+").replace(/_/g, "/"));
  return Uint8Array.from(s, (c) => c.charCodeAt(0));
}

const pack = async (text) => toBase64url(await pipe(new TextEncoder().encode(text), new CompressionStream("deflate-raw")));
const unpack = async (data) => new TextDecoder().decode(await pipe(fromBase64url(data), new DecompressionStream("deflate-raw")));

// the fragment for a project {name, modules: [{path, source}]}
export async function encodeProject(project) {
  const ms = project.modules;
  if (!project.config && ms.length === 1 && /^Main\.(elm|fic)$/.test(ms[0].path)) return "#" + ms[0].path.slice(5) + "=" + (await pack(ms[0].source));
  return "#p=" + (await pack(JSON.stringify({ name: project.name, modules: ms.map((m) => [m.path, m.source]), ...(project.config ? { config: project.config } : {}) })));
}

// {name, modules} of a fragment, or null when it holds no program (or a broken one)
export async function decode(hash) {
  const m = /^#?(elm|fic|p)=([A-Za-z0-9_-]+)$/.exec(hash || "");
  if (!m) return null;
  try {
    const text = await unpack(m[2]);
    if (m[1] !== "p") return { name: "Shared program", modules: [{ path: "Main." + m[1], source: text }] };
    const j = JSON.parse(text);
    const modules = j.modules.map(([path, source]) => ({ path: String(path), source: String(source) }));
    if (!modules.length || modules.some((x) => !/^[A-Z][A-Za-z0-9_]*(\/[A-Z][A-Za-z0-9_]*)*\.(elm|fic)$/.test(x.path))) return null;
    return { name: String(j.name || "Shared project"), modules, ...(typeof j.config === "string" ? { config: j.config } : {}) };
  } catch (e) { return null; }
}
