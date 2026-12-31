#!/usr/bin/env python3
"""nonet.py -- every row that runs a compiler does so without a network (BENCH-SET5-NONET).

A cold build asks package.elm-lang.org for new packages (Registry.update), so its wall time moved with the network and the
server. Under `unshare -rn` the request fails at once and the cached registry is used. The name of the server is still
looked up: nss-resolve asks the host's systemd-resolved over a Unix socket, which a new network namespace does not cut
off (about 50 ms when its cache has run out). SYSTEMD_NSS_RESOLVE_NETWORK=0 keeps it to what it has cached.
Used by compileset.py and corpusjs.py, for the timed runs and the untimed builds before them. SCRIPT keeps the positions
of compileset.SCRIPT's arguments, which binguard.py reads.
Tests: python3 -B bench/harness/test_nonet.py
"""
import subprocess

PREFIX = ["unshare", "-rn"]
ENV = {"SYSTEMD_NSS_RESOLVE_NETWORK": "0"}
# compileset.SCRIPT with the program under PREFIX
SCRIPT = 'cd "$0" && p=$1 && shift && unshare -rn "$@" >&2 && test -s "$p" && echo ok'
LABEL = "no network"


def problem():
    """None when a program can be run without a network here, else what to say"""
    try:
        p = subprocess.run(PREFIX + ["true"], capture_output=True, text=True, timeout=30)
        said = None if p.returncode == 0 else "exit %d: %s" % (p.returncode, p.stderr.strip()[-300:])
    except (OSError, subprocess.TimeoutExpired) as e:
        said = str(e)
    return said and ("`%s true` does not work (%s): the compiler rows are timed without a network, so nothing is built"
                     % (" ".join(PREFIX), said))
