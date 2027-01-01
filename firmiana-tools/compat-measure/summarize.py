#!/usr/bin/env python3
"""summarize.py OUT -- OUT/summary.md from programs.json, left-out.json, results.jsonl (collect.py, measure.py) and the reruns
OUT/rerun-*.jsonl (in name order, each replacing the results of the programs it has). Every program that is not the same is
given its cause by causes.py; one that causes.py does not explain is listed as unexplained."""

import collections, glob, json, os, re, sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from causes import CAUSES, cause      # noqa: E402
import since      # noqa: E402

SETS = [("pkgs", "package examples (corpus/pkgs)"), ("apps", "applications (corpus/apps)"),
        ("elmlang", "elm-lang.org examples"), ("guide", "Elm guide programs")]
TARGETS = [("js", "JavaScript"), ("page", "WebAssembly page"), ("native", "native")]
NEEDS_HOST = "built, Elm's page does not run in jsdom"
REFUSED = ("wrappercase", "surrogate", "markup")      # documented causes that stop the build; the others build and behave otherwise
NO_RESOLVE = ("CORRUPT PACKAGE DATA", "PROBLEM DOWNLOADING PACKAGE", "INCOMPATIBLE DEPENDENCIES", "ERROR IN DEPENDENCIES",
              "CORRUPT CACHE", "MISSING DEPENDENCY", "PROBLEM WITH VERSION")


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
          "", "node %s ran Elm's build and ours. FMN_STRICT_CHECKS=%s." % (fmn.get("node", "not recorded"),
                                                                           fmn.get("strict") or "unset"),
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
            ("(a) Firmiana bug", lambda t: cat(t, "a")), ("(c) variation on Elm's side", lambda t: cat(t, "c")), ("(d) documented difference", lambda t: cat(t, "d")),
            ("(e) limitation not documented", lambda t: cat(t, "e")), ("not explained", lambda t: count(t, "unexplained")),
            ("not applicable (JS ports, elm/http, third-party JavaScript)", lambda t: count(t, "na")),
            ("not compared: Elm's own page needs JavaScript from its host", lambda t: count(t, "host"))]
    rows = [[name] + [f(t) for t, _ in TARGETS] for name, f in keys]
    rows.append(["total"] + [len(v[t]) for t, _ in TARGETS])
    md += table(rows, ["verdict"] + [n for _, n in TARGETS])
    md += ["", "(b) harness faults are not in the table: the harness was repaired and those programs run again.",
           "", "Harness faults repaired in December: stack-trace lines of console messages were compared (`elm-knobs`, a download "
           "example); jsdom lacked `URL.createObjectURL`; the native print of a static view was compared with a DOM whose "
           "styles jsdom had rewritten; a kernel file without a final newline hid a definition from the JavaScript identity "
           "check (`elm-mapbox`); workers with timers ran on two different clocks. Repaired before this run: pages were never "
           "given flags; a `Browser.application` had no URL and did not start; the mark for the lazy repair was the wrong way "
           "round."]

    # against December
    old = os.path.join(os.path.dirname(os.path.abspath(out)), "compat-measure")
    worse, better = since.compare(old, built, TARGETS)
    then = since.counts(os.path.join(old, "summary.md"))
    md += ["", "## Against December (17 Dec, 6d123fc9)", ""]
    md += table([[name] + [x for i, (t, _) in enumerate(TARGETS) for x in (then.get(name, [0, 0, 0])[i], f(t))]
                 for name, f in keys + [("total", lambda t: len(v[t]))]],
                ["verdict"] + ["%s %s" % (n, w) for _, n in TARGETS for w in ("then", "now")])
    md += ["", "`case` around main and NaN identity (12 programs) were (e) in December; the guide documents them now (4.8). "
           "None of December's (a) causes remains; the (a) now is another fault."]
    md += ["", "Became the same: " + "; ".join("%s %d (%d were different or did not build, %d were not compared)" %
           (n, len(better[t]), sum(w == since.BAD for _, w in better[t]), sum(w != since.BAD for _, w in better[t]))
           for t, n in TARGETS) + "."]
    bad = sorted(set(i for ids in worse.values() for i in ids))
    md += ["", "Became worse (%d programs, %d results):" % (len(bad), sum(map(len, worse.values()))), ""]
    md += table([["`%s`" % i, ", ".join(n for t, n in TARGETS if i in worse[t]),
                  ", ".join(sorted(set(CAUSES[v[t][i]]["cat"] if v[t][i] in CAUSES else v[t][i]
                                       for t, _ in TARGETS if i in worse[t])))] for i in bad], ["program", "targets", "cause"])

    js = [r for r in built if r.get("js") == "listed"]
    md += ["", "## JavaScript", "",
           "%d files are byte for byte Elm's. %d differ only by intended changes; the pages of %d of these were run in jsdom "
           "with the same trace as Elm's, the others reach ports, elm/http or third-party JavaScript or need a host." %
           (count("js", "same"), len(js), sum(r.get("jstrace") == "same" for r in js)),
           "", "Intended changes, by program: " + ", ".join("%s %d" % (k, n) for k, n in collections.Counter(
               k for r in js for k in r.get("js_kinds", [])).most_common()) +
           ". All of these are listed in the guide, 4.11: the table (the setter guards are its row for Elm issues #2032, #2060, "
           "#2144, #2245) and, for keyed and lazy nodes, the two points after it."]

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
    md += ["", "## Variation on Elm's side (c)", ""]
    md += table([[c["text"], len(programs_of(k))] for k, c in CAUSES.items() if c["cat"] == "c" and k in by_cause],
                ["what", "programs"])
    md += ["", "## Documented differences (d)", ""]
    md += table([[c["text"], c["phase"], len(programs_of(k))] for k, c in CAUSES.items() if c["cat"] == "d" and k in by_cause],
                ["what", "where it is documented", "programs"])
    if "unexplained" in by_cause:
        md += ["", "## Not explained", ""] + ["- `%s` (%s)" % (i, ", ".join(t for t in by_cause["unexplained"] if i in
               by_cause["unexplained"][t])) for i in programs_of("unexplained")]

    # quotable
    same_js, intended = count("js", "same"), count("js", "intended")
    js_bad = len(built) - same_js - intended
    page_run = count("page", "same") + sum(cat("page", c) for c in "acde") + count("page", "unexplained")
    host = count("page", "host")
    nat_same, gui = count("native", "same"), count("native", "gui")
    nat_bad = len(built) - nat_same - gui - count("native", "na") - count("native", "host")
    having = lambda pred: len(set(i for k, c in CAUSES.items() if k in by_cause and pred(k, c) for i in programs_of(k)))
    moved = sum(1 for r in built if r.get("page") == "same" and r.get("snaps", 0) > 1)
    stopped = [r.get("elm_msg") for r in all_ if r.get("elm") in ("project", "other")]
    unresolved = sum(t in NO_RESOLVE for t in stopped)
    na = count("page", "na")
    md += ["", "## Lines the website could quote", "", "```text",
           "We tried %d real Elm programs from published packages, apps, elm-lang.org and the Elm guide; Elm 0.19.3 builds %d." %
           (len(programs), len(built)),
           "%d were left out because Elm 0.19.3 itself cannot set up their projects: for %d their packages no longer resolve "
           "(%d of them: a hash that no longer fits), for %d the project's folders, file names or elm.json are wrong. Elm reports a compile "
           "error in the other %d." % (len(stopped), unresolved, stopped.count("CORRUPT PACKAGE DATA"), len(stopped) - unresolved,
                                       sum(r.get("elm") == "compile" for r in all_)),
           "\"Same\" means: the same file, or the same page at every step as Elm's under one short script of clicks and keys, "
           "under jsdom, not a real browser.",
           "JavaScript: Firmiana builds %d of the %d; %d files are byte for byte what Elm writes." %
           (same_js + intended, len(built), same_js),
           "The other %d differ only by deliberate fixes of Elm crashes and kernel bugs; we also ran the pages of %d of them, with "
           "the same result as Elm's." % (intended, sum(r.get("jstrace") == "same" for r in js)),
           "%d of the %d use ports, elm/http or third-party JavaScript; we did not compare them on WebAssembly or native." %
           (na, len(built)),
           "WebAssembly: %d of the %d programs compared draw the same pages as Elm's build; %d of those changed the page after "
           "its first drawing (%d more needs JavaScript from its host)." % (count("page", "same"), page_run, moved, host),
           "Native: %d console and static programs print exactly what Elm's build shows; %d do not build or differ." %
           (nat_same, nat_bad),
           "%d interactive programs build as native desktop apps; they are built and not run." % gui,
           "Why programs differ or do not build, counted once each:",
           "  %d: a Firmiana bug" % having(lambda k, c: c["cat"] == "a"),
           "  %d: a documented limitation stops the build (%d of them: a `case` that chooses the program before `main`)" %
           (having(lambda k, c: c["cat"] == "d" and k in REFUSED), len(programs_of("wrappercase"))),
           "  %d: a documented difference in behaviour" % having(lambda k, c: c["cat"] == "d" and k not in REFUSED),
           "  %d: the last digits of floats, which differ between versions of the JavaScript host that runs Elm's own build" %
           having(lambda k, c: c["cat"] == "c"),
           "A test with one short script is evidence, not a proof that two programs behave the same.",
           "```", "",
           "## Not checked", "",
           "- Native `.gui` apps are built, not run; their flags are not checked.",
           "- One generic input script; a program that needs other input is only compared as far as it gets.",
           "- `--optimize`, `--debug`, Windows and macOS, and real browsers.",
           "- Programs with ports, elm/http or third-party JavaScript on WebAssembly and native.",
           "- Programs whose Elm page needs JavaScript from its host (%d) were built and not compared." % host,
           "- Flags: one sample value per program, the same for Elm and Firmiana.",
           "- The run used one node version; only the two float cases were run again under another.",
           "- Without FMN_STRICT_CHECKS a refused check does not stop the build: what titan/elm-naive-ui does then is not checked."]
    with open(os.path.join(out, "summary.md"), "w") as f: f.write("\n".join(md) + "\n")
    print("summary.md:", len(all_), "of", len(programs), "unexplained:", len(programs_of("unexplained")),
          "js not same/intended:", js_bad)


if __name__ == "__main__":
    main(sys.argv[1])
