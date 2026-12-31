#!/usr/bin/env python3
"""summarize.py OUT -- OUT/summary.md from programs.json, left-out.json, results.jsonl (collect.py, measure.py) and the reruns
OUT/rerun-*.jsonl (in name order, each replacing the results of the programs it has). Every program that is not the same is
given its cause by causes.py; one that causes.py does not explain is listed as unexplained."""

import collections, glob, json, os, re, sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from causes import CAUSES, cause      # noqa: E402

SETS = [("pkgs", "package examples (corpus/pkgs)"), ("apps", "applications (corpus/apps)"),
        ("elmlang", "elm-lang.org examples"), ("guide", "Elm guide programs")]
TARGETS = [("js", "JavaScript"), ("page", "WebAssembly page"), ("native", "native")]
NEEDS_HOST = "built, Elm's page does not run in jsdom"


def table(rows, header):
    out = ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
    return out + ["| " + " | ".join(str(c) for c in r) + " |" for r in rows]


def lines(path):
    return [json.loads(l) for l in open(path) if l.strip()]


def verdict(r, target):
    """same, intended, gui (built, not run), na, host (Elm's page needs a JavaScript host), a cause key, or unexplained"""
    v = r.get(target)
    if target == "js":
        if v == "identical": return "same"
        if v == "listed" and r.get("jstrace") != "differs": return "intended"
    else:
        if v == "n/a": return "na"
        if v == "same": return "same"
        if v == "built (gui, not run)": return "gui"
        if v == NEEDS_HOST: return "host"
        if v == "built, nothing to compare with": return "host"
    return cause(r["id"], r.get(target + "_msg", "")) or "unexplained"


def main(out):
    load = lambda n: json.load(open(os.path.join(out, n)))
    programs, left = load("programs.json"), load("left-out.json")
    first = {r["id"]: r for r in lines(os.path.join(out, "results.jsonl"))}
    res, changed = dict(first), []
    for p in sorted(glob.glob(os.path.join(out, "rerun-*.jsonl"))):
        for r in lines(p): res[r["id"]] = r
    all_ = [res[p["id"]] for p in programs if p["id"] in res]
    built = [r for r in all_ if r.get("elm") == "ok"]
    v = {t: {r["id"]: verdict(r, t) for r in built} for t, _ in TARGETS}
    count = lambda t, key: sum(1 for x in v[t].values() if x == key)
    cat = lambda t, c: sum(1 for x in v[t].values() if x in CAUSES and CAUSES[x]["cat"] == c)
    by_cause = collections.defaultdict(lambda: collections.defaultdict(list))
    for t, _ in TARGETS:
        for i, x in v[t].items():
            if x in CAUSES or x == "unexplained": by_cause[x][t].append(i)
    programs_of = lambda k: sorted(set(i for ids in by_cause[k].values() for i in ids))

    fmn = load("compiler.json")
    errors = [r["id"] for r in all_ if r.get("harness_error")]
    md = ["# COMPAT-measure2: real Elm programs built by Firmiana and by Elm 0.19.3", "",
          "Firmiana: commit %s, sha256 %s. Elm: bin/elm0193 (0.19.3). %d of %d programs have a result, %d of them with an "
          "error of the harness itself (not counted)." % (fmn["commit"], fmn["sha256"], len(all_), len(programs), len(errors)),
          "", "## Found", ""]
    rows = []
    for s, label in SETS:
        rs = [r for r in all_ if r["set"] == s]
        rows.append([label, sum(p["set"] == s for p in programs), sum(r.get("elm") == "ok" for r in rs),
                     sum(r.get("elm") in ("project", "other") for r in rs), sum(r.get("elm") == "compile" for r in rs)])
    rows.append(["total", len(programs), len(built), sum(r.get("elm") in ("project", "other") for r in all_),
                 sum(r.get("elm") == "compile" for r in all_)])
    md += table(rows, ["set", "found", "Elm builds it", "dependencies do not resolve", "Elm reports an error in it"])
    why = collections.Counter((l["set"], "the same program as one of elm-lang.org's" if l["why"].startswith("the same program")
                               else l["why"]) for l in left)
    md += ["", "Not counted as found:", ""] + table([[dict(SETS)[s], w, n] for (s, w), n in sorted(why.items())],
                                                    ["set", "why", "files"])
    md += ["", "Elm's errors, by title: " + ", ".join("%s %d" % (t, n) for t, n in collections.Counter(
        r.get("elm_msg") for r in all_ if r.get("elm") in ("compile", "project")).most_common(8)) + ".",
        "%d programs got a `module Main exposing (..)` line first (Elm 0.19.3 wants one; both compilers got the same file)."
        % sum(bool(r.get("added_module_line")) for r in built)]

    # per target
    md += ["", "## Sorted counts, per target", "", "Of the %d programs Elm builds." % len(built), ""]
    keys = [("same as Elm", lambda t: count(t, "same")), ("differs only by intended changes (JS)", lambda t: count(t, "intended")),
            ("built as a desktop app, not run", lambda t: count(t, "gui")),
            ("(a) Firmiana bug", lambda t: cat(t, "a")), ("(d) documented difference", lambda t: cat(t, "d")),
            ("(e) limitation not documented", lambda t: cat(t, "e")), ("not explained", lambda t: count(t, "unexplained")),
            ("not applicable (JS ports, elm/http, third-party JavaScript)", lambda t: count(t, "na")),
            ("not compared: Elm's own page needs JavaScript from its host", lambda t: count(t, "host"))]
    rows = [[name] + [f(t) for t, _ in TARGETS] for name, f in keys]
    rows.append(["total"] + [len(v[t]) for t, _ in TARGETS])
    md += table(rows, ["verdict"] + [n for _, n in TARGETS])
    md += ["", "(b) harness faults and (c) variation on Elm's side are not in the table: the harness was fixed and those "
           "programs run again, and each then came out as one of the rows above.",
           "", "Harness faults fixed (b): stack-trace lines of console messages were compared (`elm-knobs`, a download "
           "example); jsdom lacked `URL.createObjectURL`; the native print of a static view was compared with a DOM whose "
           "styles jsdom had rewritten; a kernel file without a final newline hid a definition from the JavaScript identity "
           "check (`elm-mapbox`); workers with timers ran on two different clocks (now `FMN_TIME`, `elm-retry`)."]

    js = [r for r in built if r.get("js") == "listed"]
    md += ["", "## JavaScript", "",
           "%d files are byte for byte Elm's. %d differ only by intended changes; the pages of %d of these were run in jsdom "
           "with the same trace as Elm's, the others reach ports, elm/http or third-party JavaScript or need a host." %
           (count("js", "same"), len(js), sum(r.get("jstrace") == "same" for r in js)),
           "", "Intended changes, by program: " + ", ".join("%s %d" % (k, n) for k, n in collections.Counter(
               k for r in js for k in r.get("js_kinds", [])).most_common()) +
           ". The setter guards (`Firmiana.JsDomPatch`) are **not in the guide's table 4.11**, which says that everything else is "
           "byte for byte Elm's."]

    # flags
    given = [r for r in built if "flags" in r]
    md += ["", "## Flags given", "",
           "%d programs have flags other than () and were started with a sample made from Elm's flags decoder, the same one for "
           "Elm's page and every one of Firmiana's. Their verdicts: %s." % (len(given), "; ".join(
               "%s: %s" % (n, ", ".join("%s %d" % x for x in collections.Counter(v[t][r["id"]] for r in given).most_common()))
               for t, n in TARGETS))]
    refused = [r["id"] for r in built if "flags" not in r and ("flags_refused" in r or "flags_err" in r)]
    if refused: md += ["", "No sample that Elm's page starts with: " + ", ".join("`%s`" % i for i in refused) + "."]
    md += [""] + table([["`%s`" % r["id"], "`%s`" % r["flags"].replace("|", "\\|")] for r in given], ["program", "flags"])

    # causes
    def cause_rows(cats):
        rows = []
        for k, c in CAUSES.items():
            if c["cat"] not in cats or k not in by_cause: continue
            case = "findings/" + c["case"] if c["case"] else "(programs only)"
            where = ", ".join("%s %d" % (n, len(by_cause[k][t])) for t, n in
                              (("js", "JS"), ("page", "WASM"), ("native", "native")) if by_cause[k][t])
            rows.append([c["cat"], c["text"], case, c["phase"], c["size"] or "", len(programs_of(k)), where])
        return sorted(rows, key=lambda r: (r[0], -r[5]))

    header = ["", "what", "reduced case", "where", "size", "programs", "targets"]
    md += ["", "## Bugs (a) and undocumented limitations (e)", ""] + table(cause_rows("ae"), header)
    md += ["", "A `.gui` app of a program with a fault that shows only at run time (the property crash; `flags of type {}` "
           "given through an alias) builds, and was not run."]
    md += ["", "## Documented differences (d)", ""]
    md += table([[c["text"], c["phase"], len(programs_of(k))] for k, c in CAUSES.items() if c["cat"] == "d" and k in by_cause],
                ["what", "where it is documented", "programs"])
    if "unexplained" in by_cause:
        md += ["", "## Not explained", ""] + ["- `%s` (%s)" % (i, ", ".join(t for t in by_cause["unexplained"] if i in
               by_cause["unexplained"][t])) for i in programs_of("unexplained")]

    # quotable
    same_js, intended = count("js", "same"), count("js", "intended")
    js_bad = len(built) - same_js - intended
    page_run = count("page", "same") + cat("page", "a") + cat("page", "d") + cat("page", "e") + count("page", "unexplained")
    host = count("page", "host")
    nat_same, gui = count("native", "same"), count("native", "gui")
    nat_bad = len(built) - nat_same - gui - count("native", "na") - count("native", "host")
    bug_programs = set(i for k, c in CAUSES.items() if c["cat"] in "ae" and k in by_cause for i in programs_of(k))
    moved = sum(1 for r in built if r.get("page") == "same" and r.get("snaps", 0) > 1)
    md += ["", "## Lines the website could quote", "", "```text",
           "We tried %d real Elm programs from published packages, apps, elm-lang.org and the Elm guide; Elm 0.19.3 builds %d." %
           (len(programs), len(built)),
           "\"Same\" means: the same file, or the same page at every step as Elm's under one short script of clicks and keys.",
           "JavaScript: Firmiana builds %d of the %d; %d files are byte for byte what Elm writes." %
           (same_js + intended, len(built), same_js),
           "The other %d differ only by deliberate fixes of Elm crashes and kernel bugs." % intended,
           "WebAssembly: %d programs run with no JavaScript of their own (no ports, third-party code or elm/http); those with flags "
           "were given one sample value." % page_run,
           "%d of those %d draw the same pages as Elm's build; %d of them changed the page after its first drawing." %
           (count("page", "same"), page_run, moved),
           "Native: %d console and static programs print exactly what Elm's build shows; %d do not build or differ." %
           (nat_same, nat_bad),
           "%d interactive programs build as native desktop apps; we have not run those." % gui,
           "The differences we found are listed with their causes: %d programs hit a Firmiana bug or missing feature." %
           len(bug_programs),
           "A test with one short script is evidence, not a proof that two programs behave the same.",
           "```", "",
           "## Not checked", "",
           "- Native `.gui` apps are built, not run.",
           "- One generic input script; a program that needs other input is only compared as far as it gets.",
           "- `--optimize`, `--debug`, Windows and macOS.",
           "- Pages that use elm/http are not run (no network), though the WASM page supports it.",
           "- The %d programs whose Elm page needs JavaScript from its host were built and not compared." % host,
           "- Flags: one sample value per program, the same for Elm and Firmiana; `.gui` apps are not run, so theirs are not "
           "checked."]
    with open(os.path.join(out, "summary.md"), "w") as f: f.write("\n".join(md) + "\n")
    print("summary.md:", len(all_), "of", len(programs), "unexplained:", len(programs_of("unexplained")),
          "js not same/intended:", js_bad)


if __name__ == "__main__":
    main(sys.argv[1])
