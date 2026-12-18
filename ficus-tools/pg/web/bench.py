#!/usr/bin/env python3
"""bench.py SITE OUT.json chrome|firefox [QUERY] -- PG-MEASURE: bench.html of SITE (a directory with bench.html, pg_wasi.mjs,
ficus.wasm, home-*.tar, app.tar, apperr.tar) in a headless browser, served from 127.0.0.1; waits for the page's POST /result.
Each program runs as systemd-run --user --scope (MemoryMax=10G, no swap) under timeout; the browser gets a fresh profile."""
import os, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]


def port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p


def main():
    site, out, which = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]), sys.argv[3]
    query = sys.argv[4] if len(sys.argv) > 4 else ""
    p = port()
    if os.path.exists(out): os.remove(out)
    server = subprocess.Popen(CAP + ["timeout", "1800", sys.executable, os.path.join(HERE, "pg_serve.py"), site, out, str(p)])
    time.sleep(1)
    url = "http://127.0.0.1:%d/bench.html?%s" % (p, query)
    prof = tempfile.mkdtemp(prefix="pgprof-")
    if which == "chrome":
        cmd = ["google-chrome", "--headless=new", "--no-first-run", "--disable-gpu", "--user-data-dir=" + prof, "--enable-precise-memory-info", url]
    else:
        cmd = ["firefox", "--headless", "--no-remote", "--profile", prof, url]
    browser = subprocess.Popen(CAP + ["timeout", "1800"] + cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    server.wait()
    browser.terminate()
    try: browser.wait(20)
    except subprocess.TimeoutExpired: browser.kill()
    print(open(out).read() if os.path.exists(out) else "no result")


if __name__ == "__main__":
    main()
