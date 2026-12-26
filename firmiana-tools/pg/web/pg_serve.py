#!/usr/bin/env python3
"""pg_serve.py DIR RESULT.json PORT -- PG-MEASURE: serves DIR on 127.0.0.1:PORT (application/wasm for .wasm, no caching) and
writes the body of the first POST /result to RESULT.json, then stops. bench.py starts it with a browser."""
import http.server, sys

DIR, RESULT, PORT = sys.argv[1], sys.argv[2], int(sys.argv[3])


class H(http.server.SimpleHTTPRequestHandler):
    extensions_map = dict(http.server.SimpleHTTPRequestHandler.extensions_map, **{".wasm": "application/wasm", ".mjs": "text/javascript"})

    def __init__(self, *a, **k): super().__init__(*a, directory=DIR, **k)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, *a): pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        open(RESULT, "wb").write(body)
        self.send_response(200); self.end_headers()
        self.server.done = True


s = http.server.HTTPServer(("127.0.0.1", PORT), H)
s.done = False
while not s.done: s.handle_request()
