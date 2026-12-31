"""causes.py -- why a program of the compat measure is not the same as Elm's (COMPAT-sort, 2026-12-18): every difference of the
first run was read by hand, and each cause has one entry here.

Categories: a compiler or runtime bug; b harness fault (fixed in compare.py and measure.py, so it has no entry); c variation on
Elm's side (none left once a worker's clock is virtual); d documented difference; e limitation that is not documented.
`when` says which results a cause explains: a pattern on the build message, or program names for a fault seen at run time.
FINDINGS is results/compat-measure2/findings, or December's results/compat-measure/findings.
COMPAT-measure2 (2026-12-31): the entries of December's bugs that COMPAT-FIX1 and COMPAT-FIX2 repaired are gone (none of their
programs fails any more), and lazyrecord with them."""

import re

A = [  # (key, category, phase, size, case, one line, pattern on the message, program names)
    ("emptyflags", "a", "C back end, flags of type {}", "S", "EmptyRecordFlagsBlank.elm",
     "`Browser.document` with flags of type {} draws nothing and says nothing, and `Browser.application` traps",
     None, ["elm-with-ui/examples/helloworld"]),
    ("nanidentity", "e", "value model: an unboxed value has no identity", "M", "NanIdentity.elm",
     "`x == x` is False when x holds a NaN, where Elm's same object is True (harrysarson/elm-hacky-unique relies on it)",
     None, ["elm-page/examples/Emitter", "elm-page/examples/Page/src/01_minimal"]),
    ("wrappercase", "e", "monomorphisation, the wrapper around main", "M", "CaseMain.elm",
     "a `case` that chooses between Browser programs on the way to main is refused (elm-examples-helper)",
     r"no `if` or `case`", []),
    ("flags", "d", "docs/E3A-NOTES.md, deviation 7 (not in the user guide)", None, "ValueFlags.elm",
     "flags of type Json.Value that the page does not give: Firmiana stops, Elm passes `undefined` on",
     r"does not pass JavaScript", []),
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
