#!/usr/bin/env python3
"""jsid_diff.py -- the intended differences of Firmiana's JavaScript from Elm 0.19.3's (COMPAT-2), for the identity gates.

firmiana-tests/jsid-expect.txt lists the programs that differ for good (unlike identity-expect.txt, which is per branch). A listed
program passes only when, definition by definition, its two files differ in nothing but
  - a function whose tail call loop makes a closure, rewritten with `$loop$step` (Firmiana.JsTailClosure), and
  - the test of `target="_self"` in the Browser kernel (Firmiana.JsLinkPatch), and
  - in a page (FIRMIANA.html), the backslash in `<\\!--` and `<\\/script` (Firmiana.ScriptEscape),
  - elm/virtual-dom's kernel as Firmiana.JsDomPatch changes it (COMPAT-3): its call sites of the _VirtualDom_fmn functions, the
    wrappers of _VirtualDom_render and _VirtualDom_virtualize, and those functions and variables (definitions of their own,
    after the kernel's, with their comment),
  - the kernel's two repairs for keyed and lazy nodes (KEYED-1): one condition in _VirtualDom_diffKeyedKids, and one line in
    _VirtualDom_addDomNodesHelp (DOM_REPAIRS),
with the same definitions in the same order. So a listed program still catches any other change.

  jsid_diff.py has PROGRAM MODE ELM.js FIRMIANA.js    exit 0 and the reason when listed and explained, else exit 1
  jsid_diff.py elmdiff OUTDIR                      the number of elmdiff's app OUTPUT_DIFFs that are listed and explained
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import identity_expect      # noqa: E402

EXPECT = os.path.join(HERE, "jsid-expect.txt")
SELF_NEW = "(!domNode.target || /^_self$/i.test(domNode.target))"
SELF_OLD = "!domNode.target"
SCRIPT_ESCAPE = re.compile(r"<\\(?=!--|/script)", re.I)
# COMPAT-3 (Firmiana.JsDomPatch): the kernel's text as Firmiana changes it -> Elm's
DOM_PATCH = [("&& _VirtualDom_fmnProp(domNode, key, value);", "&& (domNode[key] = value);"),
             ("? _VirtualDom_fmnAttr(domNode, key, value)", "? domNode.setAttribute(key, value)"),
             ("? _VirtualDom_fmnAttrNS(domNode, namespace, key, value)", "? domNode.setAttributeNS(namespace, key, value)"),
             ("_VirtualDom_fmnKids(domNode, vNode, eventNode);\n\tvar childNodes", "var childNodes"),
             ("_VirtualDom_fmnTop = rootDomNode;\n\t_VirtualDom_addDomNodes(", "_VirtualDom_addDomNodes(")]
# the wrappers of _VirtualDom_render and _VirtualDom_virtualize (Elm's own function follows, renamed)
DOM_WRAPS = [("function _VirtualDom_render(vNode, eventNode)\n{\n\tvar domNode = _VirtualDom_fmnRender(vNode, eventNode);\n"
              "\t_VirtualDom_fmnOwn.add(domNode);\n\treturn domNode;\n}\n\nfunction _VirtualDom_fmnRender(vNode, eventNode)",
              "function _VirtualDom_render(vNode, eventNode)"),
             ("function _VirtualDom_virtualize(node)\n{\n\t_VirtualDom_fmnOwn.add(node);\n\treturn _VirtualDom_fmnVirtualize(node);\n}\n\n"
              "function _VirtualDom_fmnVirtualize(node)", "function _VirtualDom_virtualize(node)")]
DOM_DEFS = re.compile(r"^// Firmiana \(COMPAT-3\)[^\n]*\n|^function _VirtualDom_fmn\w*\([^\n]*\n\{\n(?:.*\n)*?\}\n|^var _VirtualDom_fmn[^\n]*\n", re.M)
# KEYED-1: each in its own function only, once: (function, Firmiana's text, Elm's)
DOM_REPAIRS = [("_VirtualDom_diffKeyedKids", re.compile(re.escape("if (xNext && yNext && xNextKey === yNextKey)")), "if (xNext && xNextKey === yNextKey)"),
               ("_VirtualDom_addDomNodesHelp", re.compile(r"patch\.\w+ = domNode;\n\t\t\t(?=_VirtualDom_addDomNodes\(domNode, vNode\.)"), "")]
OLD_MATCH = "\t\tvar newMatch = undefined;\n\t\tvar oldMatch = undefined;\n\n"      # elm/virtual-dom 1.0.0 and 1.0.1 lack it
BLANKS = re.compile(r"\n{2,}")


def dom_defs_removed(path):
    """the file without the definitions of Firmiana.JsDomPatch (and their comment), blank lines as one"""
    text = open(path, encoding="utf-8", errors="replace").read()
    for new, old in DOM_WRAPS: text = text.replace(new, old)
    return DOM_DEFS.sub("", text)


def definitions(path, text=None):
    """the top level `var` and `function` definitions of a generated file, in order: [(name, text)]"""
    out, name, buf = [], "", []
    for line in (open(path, encoding="utf-8", errors="replace") if text is None else text.splitlines(True)):
        m = re.match(r"(?:var|function) ([$\w]+)", line)
        if m:
            out.append((name, "".join(buf)))
            name, buf = m.group(1), []
        buf.append(line)
    out.append((name, "".join(buf)))
    return out


def unexplained(elm, firmiana):
    """None when every difference is one of those above, else a description of the first other one"""
    page = firmiana.endswith(".html")
    a, b = definitions(elm), definitions(firmiana, dom_defs_removed(firmiana))
    if [n for n, _ in a] != [n for n, _ in b]: return "the files do not have the same definitions"
    for (name, x), (_, y) in zip(a, b):
        if x == y: continue
        if "$loop$step" in y and "$loop$step" not in x: continue
        y = y.replace(SELF_NEW, SELF_OLD)
        if page: y = SCRIPT_ESCAPE.sub("<", y)
        for new, old in DOM_PATCH: y = y.replace(new, old)
        if name == "_VirtualDom_diffKeyedKids" and OLD_MATCH not in x: y = y.replace(OLD_MATCH, "", 1)
        for where, new, old in DOM_REPAIRS:
            if name == where: y = new.sub(lambda _: old, y, count=1)
        if y == x or BLANKS.sub("\n", y) == BLANKS.sub("\n", x): continue
        return "unexplained difference in %s" % (name or "the head of the file")
    return None


def reason(program, mode, elm, firmiana):
    why = identity_expect.listed(program, mode, identity_expect.load(EXPECT))
    if why is None: return None
    other = unexplained(elm, firmiana)
    if other:
        print("jsid_diff: %s %s is listed, but: %s" % (program, mode, other), file=sys.stderr)
        return None
    return why


def elmdiff(outdir):
    n = 0
    for line in open(os.path.join(outdir, "results.jsonl"), encoding="utf-8"):
        r = json.loads(line)
        if r["kind"] != "app" or r["category"] != "OUTPUT_DIFF": continue
        label = "%s__%s__%s__%s" % (r["kind"], r["name"], r["mode"], r["entry"])
        d = os.path.join(outdir, "diffs", re.sub(r"[^A-Za-z0-9._-]+", "_", label))
        if reason("apps/%s/%s" % (r["name"], r["entry"]), r["mode"], os.path.join(d, "a.txt"), os.path.join(d, "b.txt")): n += 1
    return n


if __name__ == "__main__":
    if len(sys.argv) == 6 and sys.argv[1] == "has":
        why = reason(*sys.argv[2:])
        if why: print(why); sys.exit(0)
        sys.exit(1)
    if len(sys.argv) == 3 and sys.argv[1] == "elmdiff":
        print(elmdiff(sys.argv[2])); sys.exit(0)
    print("usage: jsid_diff.py has PROGRAM MODE ELM.js FIRMIANA.js | jsid_diff.py elmdiff OUTDIR", file=sys.stderr); sys.exit(2)
