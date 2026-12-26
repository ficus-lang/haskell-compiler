// WEB-http: the local HTTP test server of firmiana-tests/webhttp/run.py. Listens on 127.0.0.1 (an ephemeral port) and prints
// "PORT REFUSED": its port, and a port that was bound and closed again, so a connection there is refused (NetworkError).
// No Date header (sendDate off), so every answer is the same in every run.
//   /text /utf8 /json /headers /bom /bom2     fixed bodies (/headers: a repeated header, an empty value, a value with ": ")
//   /status/N                        status N, body "status N" (204: no body)
//   /redirect                        302 to /text
//   /delay/MS                        "delayed MS" after MS ms
//   /bytes                           a u32 big endian count, then that many bytes
//   /big                             256 KB with Content-Length, in 8 writes 20 ms apart (progress events)
//   /chunked                         the same without Content-Length (chunked: Receiving with size Nothing)
//   /echo                            JSON: method, content-type, x-a, x-b, the body (UTF-8 text, else hex), multipart parts parsed
import http from "node:http";
import net from "node:net";

const big = Buffer.alloc(256 * 1024, 0);
for (let i = 0; i < big.length; i++) big[i] = (i * 7 + 3) & 255;
const binary = (() => {
  const n = 300, b = Buffer.alloc(4 + n);
  b.writeUInt32BE(n, 0);
  for (let i = 0; i < n; i++) b[4 + i] = (i * 13) & 255;
  return b;
})();

function parts(body, ctype) {
  const m = /boundary=(?:"([^"]+)"|([^;]+))/.exec(ctype || "");
  if (!m) return null;
  const boundary = "--" + (m[1] || m[2]);
  const out = [];
  const text = body.toString("latin1");
  for (const chunk of text.split(boundary).slice(1)) {
    if (chunk.startsWith("--")) break;
    const at = chunk.indexOf("\r\n\r\n");
    const head = chunk.slice(2, at), data = Buffer.from(chunk.slice(at + 4, chunk.length - 2), "latin1");
    const h = {};
    for (const l of head.split("\r\n")) { const i = l.indexOf(":"); h[l.slice(0, i).toLowerCase()] = l.slice(i + 1).trim(); }
    out.push({ disposition: h["content-disposition"].replace(/filename="[^"]*"/, 'filename="F"'), type: h["content-type"] || null,
               data: h["content-type"] ? data.toString("hex") : data.toString("utf8") });
  }
  return out;
}

const server = http.createServer((req, res) => {
  res.sendDate = false;
  res.on("error", () => {});
  const url = new URL(req.url, "http://x");
  const p = url.pathname;
  const chunks = [];
  req.on("data", (c) => chunks.push(c));
  req.on("end", () => {
    const body = Buffer.concat(chunks);
    const send = (status, text, headers = {}) => {
      res.writeHead(status, { "Content-Type": "text/plain; charset=utf-8", ...headers });
      res.end(text);
    };
    let m;
    if (p === "/text") send(200, "hello");
    else if (p === "/utf8") send(200, "café \u{1F600} 中");
    else if (p === "/bom") send(200, "\uFEFFbom");
    else if (p === "/bom2") send(200, "\uFEFF\uFEFFbom");
    else if (p === "/json") send(200, '{"items":[1,2,3],"name":"x"}', { "Content-Type": "application/json" });
    else if (p === "/headers") {
      res.setHeader("X-Dup", ["first", "second"]);
      res.setHeader("X-Empty", "");
      res.setHeader("X-Colon", "a: b: c");
      send(200, "h");
    } else if ((m = /^\/status\/(\d+)$/.exec(p))) {
      const s = +m[1];
      if (s === 204) { res.writeHead(204); res.end(); } else send(s, "status " + s);
    } else if (p === "/redirect") { res.writeHead(302, { Location: "/text" }); res.end(); }
    else if ((m = /^\/delay\/(\d+)$/.exec(p))) setTimeout(() => { if (!res.destroyed) send(200, "delayed " + m[1]); }, +m[1]);
    else if (p === "/bytes") { res.writeHead(200, { "Content-Type": "application/octet-stream", "Content-Length": binary.length }); res.end(binary); }
    else if (p === "/big" || p === "/chunked") {
      res.writeHead(200, p === "/big" ? { "Content-Type": "application/octet-stream", "Content-Length": big.length } : { "Content-Type": "text/plain" });
      const step = big.length / 8;
      let i = 0;
      const write = () => {
        if (res.destroyed) return;
        const piece = big.subarray(i * step, (i + 1) * step);
        i++;
        if (i === 8) res.end(p === "/big" ? piece : Buffer.from(piece.toString("hex").slice(0, step)));
        else { res.write(p === "/big" ? piece : Buffer.from(piece.toString("hex").slice(0, step))); setTimeout(write, 20); }
      };
      write();
    } else if (p === "/echo") {
      const ctype = req.headers["content-type"] || null;
      const multi = ctype && ctype.startsWith("multipart/form-data");
      const text = body.toString("utf8");
      const isText = Buffer.from(text, "utf8").equals(body) && !/[\x00-\x08\x7f-\x9f]/.test(text);
      send(200, JSON.stringify({
        method: req.method, ctype: multi ? "multipart/form-data; boundary=B" : ctype, xa: req.headers["x-a"] || null,
        xb: req.headers["x-b"] || null, length: body.length,
        body: multi ? parts(body, ctype) : body.length > 1000 ? "(" + body.length + " bytes)" : isText ? text : body.toString("hex"),
      }));
    } else send(404, "no route " + p);
  });
});

// a client that hangs up (a cancelled or timed out request) must not stop the server
server.on("clientError", (e, socket) => socket.destroy());
server.on("connection", (socket) => socket.on("error", () => {}));
process.on("uncaughtException", (e) => process.stderr.write("server: " + (e && e.stack || e) + "\n"));

server.listen(0, "127.0.0.1", () => {
  const port = server.address().port;
  const probe = net.createServer();
  probe.listen(0, "127.0.0.1", () => {
    const refused = probe.address().port;
    probe.close(() => console.log(port + " " + refused));
  });
});
