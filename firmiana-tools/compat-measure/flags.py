"""flags.py -- flags for the compat measure (COMPAT-measure2 B): a sample value of the flags type, taken from Elm's compiled
page (flagsample.mjs), and copies of the pages that give it to the program. The same text goes to Elm's page, to Firmiana's
JavaScript page, to the WebAssembly page and, as FMN_FLAGS, to the native program."""

import json, os, re, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
# the start of the program in the pages that `elm make` and `fmn make` write
STARTS = (".init({ node: document.getElementById(\"elm\") })",                            # JavaScript: Elm's and Firmiana's
          "await init({ hosts: globalThis.firmianaHosts, node: document.getElementById(\"elm\") })")        # WebAssembly


def browser_kinds(html):
    """which of Browser's four programs the page holds"""
    return re.findall(r"^var \$elm\$browser\$Browser\$(sandbox|element|document|application) =", html, re.M)


def samples(run, ehtml, out):
    """([sample texts], None): [] when the flags type is (); (None, why) when no sample could be made"""
    rc, got, err = run.sh(["node", os.path.join(HERE, "flagsample.mjs"), ehtml], out, 60, isolated=True, mem="4G")
    try: j = json.loads(got)
    except ValueError: return None, "exit %s %s" % (rc, err[-300:])
    if j.get("unit"): return [], None
    if "samples" in j: return j["samples"], None
    return None, j.get("error", "")


def give(path, sample):
    """a copy of the page at `path`, beside it, that starts the program with the flags `sample` (JSON text)"""
    text = open(path, encoding="utf-8", errors="surrogatepass").read()
    value = sample.replace("<", "\\u003c")
    found = [s for s in STARTS if text.count(s) == 1]
    if len(found) != 1: raise ValueError("%s: not one start of the program to give flags to" % os.path.basename(path))
    start = found[0]
    given = start.replace("init({ ", "init({ flags: %s, " % value, 1)
    dst = os.path.join(os.path.dirname(path), "flags-" + os.path.basename(path))
    with open(dst, "w", encoding="utf-8", errors="surrogatepass") as f: f.write(text.replace(start, given))
    return dst
