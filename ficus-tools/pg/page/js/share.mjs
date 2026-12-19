// share.mjs (PG-2): a program in the URL fragment, no server: #elm=DATA or #fic=DATA, DATA = base64url (no padding) of the
// source compressed with deflate-raw (CompressionStream: Chrome 103+, Firefox 113+, Safari 16.4+).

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

// the fragment for a source and its extension ("elm" or "fic")
export async function encode(source, ext) {
  return "#" + ext + "=" + toBase64url(await pipe(new TextEncoder().encode(source), new CompressionStream("deflate-raw")));
}

// {source, ext} of a fragment, or null when it holds no program (or a broken one)
export async function decode(hash) {
  const m = /^#?(elm|fic)=([A-Za-z0-9_-]+)$/.exec(hash || "");
  if (!m) return null;
  try { return { ext: m[1], source: new TextDecoder().decode(await pipe(fromBase64url(m[2]), new DecompressionStream("deflate-raw"))) }; }
  catch (e) { return null; }
}
