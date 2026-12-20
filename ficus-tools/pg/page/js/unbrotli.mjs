// unbrotli.mjs (PG-6): the compiler is served as a .br file. A browser with DecompressionStream("brotli") (by MDN: Firefox 147,
// Safari 18.4) decompresses it as it arrives; any other loads the decoder (vendor/brotli-decode.mjs) and decompresses it whole.
// A server may have undone the compression already (Content-Encoding), so the first bytes are looked at: a WebAssembly module
// starts with "\0asm", which no file we ship as .br does.
//   await unbrotli(stream) -> {body, decoder: "native" | "bundled" | "none"}     body: what new Response() takes
export function hasNative() {
  try { new DecompressionStream("brotli"); return true; } catch (e) { return false; }
}

export async function unbrotli(stream, { native = hasNative() } = {}) {
  const loading = native ? null : import("../vendor/brotli-decode.mjs");   // fetched beside the file
  if (loading) loading.catch(() => {});   // awaited below, unless it is not needed
  const reader = stream.getReader(), head = [];
  let size = 0;
  while (size < 4) {
    const { done, value } = await reader.read();
    if (done) break;
    head.push(value);
    size += value.length;
  }
  const first = head.flatMap((c) => [...c.subarray(0, 4)]).slice(0, 4);
  const plain = first.length === 4 && first[0] === 0 && first[1] === 0x61 && first[2] === 0x73 && first[3] === 0x6d;
  const whole = new ReadableStream({
    async pull(c) {
      if (head.length) { c.enqueue(head.shift()); return; }
      const { done, value } = await reader.read();
      if (done) c.close(); else c.enqueue(value);
    },
    cancel(why) { return reader.cancel(why); },
  });
  if (plain) return { body: whole, decoder: "none" };
  if (native) return { body: whole.pipeThrough(new DecompressionStream("brotli")), decoder: "native" };
  const { BrotliDecode } = await loading;
  const packed = new Uint8Array(await new Response(whole).arrayBuffer());
  const out = BrotliDecode(new Int8Array(packed.buffer));
  return { body: new Uint8Array(out.buffer, out.byteOffset, out.byteLength), decoder: "bundled" };
}
