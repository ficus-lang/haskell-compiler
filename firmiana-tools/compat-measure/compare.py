"""compare.py -- what measure.py's comparisons leave out (COMPAT-sort): differences that are the harness's, not Firmiana's.

  trace      a page trace without the stack-trace lines of console messages (they name generated files and line numbers, which
             are never Elm's)
  dom_text   the native print of a static view and the DOM of Elm's page, both with every style attribute put through jsdom's
             CSSOM, which is what Elm's `element.style[key] = value` did to Elm's side ("0" becomes "0px", colours become rgb)
  unbroken   a generated JavaScript file with `}var x` on two lines: a kernel file without a final newline otherwise hides
             the definition from jsid_diff's split"""

import json, os, re, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))


def trace(text):
    try: t = json.loads(text)
    except ValueError: return text
    t["outs"] = [o for o in t["outs"] if not (len(o) > 2 and o[1] == "console" and isinstance(o[2], str) and o[2].startswith("    at "))]
    return json.dumps(t)


def dom_text(a, b):
    """both fragments normalised by normalize.mjs"""
    p = subprocess.run(["timeout", "60", "node", os.path.join(HERE, "normalize.mjs")], input=json.dumps([a, b]),
                       capture_output=True, text=True)
    if p.returncode != 0: return a, b
    x, y = json.loads(p.stdout)
    return x, y


def unbroken(path, out):
    """a copy of path in directory out with the joined definitions split"""
    dst = os.path.join(out, "split-" + os.path.basename(path))
    text = open(path, encoding="utf-8", errors="replace").read()
    with open(dst, "w", encoding="utf-8") as f: f.write(re.sub(r"^\}var ", "}\nvar ", text, flags=re.M))
    return dst
