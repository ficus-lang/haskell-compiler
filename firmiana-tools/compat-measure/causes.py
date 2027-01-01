"""causes.py -- why a program of the compat measure is not the same as Elm's (COMPAT-sort, 2026-12-18): every difference of the
first run was read by hand, and each cause has one entry here.

Categories: a compiler or runtime bug; b harness fault (fixed in compare.py and measure.py, so it has no entry); c variation on
Elm's side (the host that runs Elm's build); d documented difference; e limitation that is not documented.
`when` says which results a cause explains: a pattern on the build message, or program names for a fault seen at run time.
FINDINGS is results/compat-measure2/findings, or December's results/compat-measure/findings.
COMPAT-measure2 (2026-12-31): the entries of December's bugs that COMPAT-FIX1 and COMPAT-FIX2 repaired are gone (none of their
programs fails any more), and lazyrecord with them. Flags are now given to the pages, so December's entry for a Json.Value
without flags is gone. The flags that Browser.document and Browser.application lost on C and WebAssembly have no entry: the job
runs only a compiler that has their repair (marker.py)."""

import re

A = [  # (key, category, phase, size, case, one line, pattern on the message, program names)
    ("tablecount", "a", "C back end, reference counts", None, None,
     "the reference-count check refuses a table view (`_pv5300`), so the C and WebAssembly builds fail under FMN_STRICT_CHECKS=1 "
     "(titan/elm-naive-ui)", None, ["elm-naive-ui/examples/"]),
    ("floatpow", "c", "the node that runs Elm's build", None, None,
     "last digits of floats: `Math.pow` of node 26 (V8 14.6) rounds differently from node 20 and 22 and from our runtime "
     "(the same under node 22.16.0)", None, ["elm-contour/examples/Plot", "elm-animator/examples/src/Basic"]),
    ("nanidentity", "d", "guide 4.8", None, None,
     "`==` on a value holding NaN is False even for the same value, where Elm says True (harrysarson/elm-hacky-unique relies on it)",
     None, ["elm-page/examples/Emitter", "elm-page/examples/Page/src/01_minimal"]),
    ("wrappercase", "d", "guide 4.8", None, None,
     "a `case` that chooses between Browser programs on the way to main is refused (elm-examples-helper)",
     r"no `if` or `case`", []),
    ("int64", "d", "guide 4.2", None, None,
     "an Int product above 2^53 is exact where Elm rounds (a generator copied from elm/random, NoRedInk/elm-random-pcg-extended)",
     None, ["elm-uuid/examples/Main"]),
    ("intpow", "d", "guide 4.3, L4", None, None, "Int ^ negative is truncated (elm-visualization's tickStep does 10 ^ -1)",
     None, ["elm-visualization/examples/PolarPlot", "elm-visualization/examples/Scatterplot"]),
    ("surrogate", "d", "guide 4.4, L9", None, None, "a surrogate literal in a dependency is a compile error (hecrj/html-parser)",
     r"surrogate, not a character", []),
    ("jsontext", "d", "guide 4.6, L27", None, None, "one fixed wording for text that is not JSON", None, ["elm-yajson/examples/JsonPrettify"]),
    ("markup", "d", "guide 4.8 and 4.9", None, None, "mdgriffith/elm-markup 3.0.1 is refused", None, ["elm-markup/examples/"]),
]

CAUSES = {c[0]: dict(zip(("key", "cat", "phase", "size", "case", "text", "pattern", "names"), c)) for c in A}


def cause(ident, message):
    """the cause of a program's failure or difference, or None when no entry explains it"""
    for c in CAUSES.values():
        if c["pattern"] and re.search(c["pattern"], message): return c["key"]
    for c in CAUSES.values():
        if any(n in ident for n in c["names"]): return c["key"]
    return None
