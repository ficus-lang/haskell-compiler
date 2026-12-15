#!/usr/bin/env python3
"""Checks that every kernel of Ficus.Mono.Kernel (kernelArity) has an ownership signature (kernelSig, STAGE4-PLAN section 8) of the
right length, and prints the table with --markdown (the table of the plan). Exit status 1 on a missing or wrong entry.

R2b (top-5 item 5): RcCheck shares the table with the Rc pass, so a wrong letter is invisible to it. The letters of AUDITED were read
against the runtime function named with each (o: the function stores, returns or drops the argument on every path; b: it only reads
it, or dups what it keeps). They are pinned here: a change of one of them must come with a change of that runtime function."""
import os, re, sys

K = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "compiler", "src", "Ficus", "Mono", "Kernel.hs")


def table():
    k = open(K, encoding="utf-8").read()
    ar = dict((m.group(1), int(m.group(2))) for m in re.finditer(r'\("([^"]+)", (\d+)\)', k[k.index("kernelArity ::"):k.index("forcedExact ::")]))
    sec = k[k.index("kernelSig ::"):k.index("-- the kernels whose arguments are never references")]
    sig = dict((m.group(1), m.group(2)) for m in re.finditer(r'\("([^"]+)", "([sbo]*)"\)', sec))
    sc = k[k.index("scalarKernels ::"):k.index("kernelResultBorrowed ::")]
    head = sc[:sc.index("++ [ (\"elm/core:Bitwise.\"")]
    for n, a in re.findall(r'\("(\w+)", (\d)\)', head): sig["elm/core:Basics." + n] = "s" * int(a)
    bw = [("and", 2), ("or", 2), ("xor", 2), ("complement", 1), ("shiftLeftBy", 2), ("shiftRightBy", 2), ("shiftRightZfBy", 2)]
    for pre in ("Bitwise", "Bitwise64"):
        for n, a in bw: sig["elm/core:%s.%s" % (pre, n)] = "s" * a
    # the Vector intrinsics (V1): one list of (name, arity, signature)
    vk = k[k.index("vectorKernels ::"):k.index("vectorKernelId ::")]
    for n, a, sg in re.findall(r'\("(\w+)", (\d+), "([sbo]*)"\)', vk):
        ar["elm/core:Vector." + n] = int(a); sig["elm/core:Vector." + n] = sg
    return ar, sig


M = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "compiler", "src", "Ficus", "Mono")
# (file under compiler/src/Ficus/Mono, the literal entry of the table, the runtime function whose ownership it states)
AUDITED = [
    ("Kernel.hs", '("append", 2, "ob")', "fic_vector_append: a consumed (in place when unique), b borrowed"),
    ("Kernel.hs", '("slice", 3, "sso")', "fic_vector_slice: v consumed (cut in place when unique, else copied and dropped)"),
    ("Kernel.hs", '("sort", 1, "o")', "fic_vsort/fic_vsort_own: consumed"),
    ("Kernel.hs", '("sortPerm", 1, "b")', "fic_vsort_perm: keys borrowed"),
    ("Kernel.hs", '("sortIdx", 2, "bo")', "fic_vsort_idx: f borrowed, idx consumed"),
    ("Kernel.hs", '("sortWith", 2, "bo")', "fic_vsort_gt (called with v, gt, f): f borrowed, v consumed"),
    ("Kernel.hs", '("fromList", 1, "b")', "vecFromListBody: the list is read, the elements dup'd"),
    ("Kernel.hs", '("toList", 1, "b")', "vecToListBody: the vector is read, the elements dup'd"),
    ("Kernel.hs", '("elm/core:Elm.JsArray.slice", "ssb")', "fic_ja_slice: a borrowed, the elements dup'd"),
    ("Kernel.hs", '("elm/core:Elm.JsArray.appendN", "sbb")', "fic_ja_appendn: both borrowed, the elements dup'd"),
    ("Kernel.hs", '("elm/json:Json.Encode.encode", "sb")', "fic_json_encode: v read"),
    ("Kernel.hs", '("elm/json:Json.Encode.string", "o")', "the argument is the result (CGen jsonBytesCall)"),
    ("Kernel.hs", '("author/project:FicOverlayJson.arrayFrom", "b")', "fic_json_array_from: the list borrowed"),
    ("Kernel.hs", '("author/project:FicOverlayJson.objectFrom", "bb")', "fic_json_object_from: both lists borrowed"),
    ("Kernel.hs", '("author/project:FicOverlayJson.objectValues", "o")', "fic_jd_list: sub stored"),
    ("Kernel.hs", '("author/project:FicOverlayJson.arrayAsList", "o")', "fic_jd_list: sub stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.null", "o")', "fic_jd_const: the constant consumed"),
    ("Kernel.hs", '("elm/json:Json.Decode.list", "o")', "fic_jd_list: sub stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.field", "oo")', "fic_jd_field: name and sub stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.index", "so")', "fic_jd_index: sub stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.oneOf", "o")', "fic_jd_oneof: the list stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.map", "oo")', "fic_jd_map1: f and d1 stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.map2", "ooo")', "fic_jd_map2: f, d1, d2 stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.decodeString", "bb")', "fic_jd_decode_string: both read (fic_jd_failure dups the text)"),
    ("Kernel.hs", '("elm/json:Json.Decode.decodeValue", "bb")', "fic_jd_decode_value: both read"),
    ("Kernel.hs", '("elm/json:Json.Decode.succeed", "o")', "fic_jd_const: the constant consumed"),
    ("Kernel.hs", '("elm/json:Json.Decode.fail", "o")', "fic_jd_fail: msg stored"),
    ("Kernel.hs", '("elm/json:Json.Decode.andThen", "oo")', "fic_jd_andthen: f and d1 stored"),
    ("WebMisc.hs", '("elm/url:Url.percentEncode", 1, "b")', "fic_url_encode: s read"),
    ("WebMisc.hs", '("elm/url:Url.percentDecode", 1, "b")', "fic_url_decode: s read"),
    ("WasmHost.hs", '(hostTaskKernelId, 2, "oo"), (hostCallKernelId, 2, "oo")', "fic_host_task: kind and req stored in the task"),
    ("BrowserFx.hs", '("elm/core:Browser.on", 3, "bbo")', "fic_bx_on: node, name read; f stored"),
    ("BrowserFx.hs", '("author/project:FicOverlayBrowser.navigate", 2, "so")', "fic_bx_nav: url stored"),
    ("BrowserFx.hs", '(decodeEventId, 2, "bb")', "fic_bx_decode: dec, val read"),
    ("BrowserFx.hs", '("author/project:FicOverlayBrowser.domCall", 2, "bb")', "fic_bx_dom: op, req read (copied into a new string)"),
    ("VDom.hs", '(core "text", 1, "b")', "fic_vdom_text: s dup'd"),
    ("VDom.hs", '(core "node", 3, "bbb")', "fic_vdom_node_any: tag dup'd, facts organized (read), kids dup'd"),
    ("VDom.hs", '(core "keyedNode", 3, "bbb")', "fic_vdom_node_any: as node, the keys dup'd"),
    ("VDom.hs", '(core "style", 2, "bb")', "fic_vdom_fact_new: both dup'd"),
    ("VDom.hs", '(core "noScript", 1, "b")', "fic_vdom_no_script: tag dup'd when returned"),
    ("VDom.hs", '(wrap "on", 2, "bb")', "fic_vdom_on: fic_vdom_fact_new"),
    ("VDom.hs", '(wrap "map", 2, "bb")', "fic_vdom_map: tagger and node dup'd"),
    ("VDom.hs", '(onEventId, 7, "bbbbbbb")', "fic_vdom_on_ev: every reference dup'd"),
    ("VDom.hs", "'b' : replicate n 'o'", "fic_vdom_lazy_s: func dup'd, the arguments stored"),
]


def audited():
    texts = {}
    bad = []
    for f, lit, why in AUDITED:
        if f not in texts: texts[f] = open(os.path.join(M, f), encoding="utf-8").read()
        if lit not in texts[f]: bad.append("%s %s (%s)" % (f, lit, why))
    return bad


def main():
    ar, sig = table()
    pins = audited()
    if pins: print("FAIL kernel signatures: an audited letter changed (R2b): " + "; ".join(pins), file=sys.stderr); return 1
    bad = [c for c in ar if c != "elm/core:Basics.append" and c not in sig] + [c for c in ar if c in sig and len(sig[c]) != ar[c]]
    if "--markdown" in sys.argv:
        print("| kernel | arity | signature | note |\n|---|---|---|---|")
        for c in ar:
            s = "bb (string), bo (list)" if c == "elm/core:Basics.append" else sig.get(c, "?")
            note = "result is a borrowed element: the pass adds the count" if c in ("elm/core:Elm.JsArray.unsafeGet", "elm/core:Vector.unsafeGet") else ""
            print("| %s | %d | `%s` | %s |" % (c, ar[c], s, note))
    print(("FAIL kernel signatures: " + ", ".join(bad)) if bad else "ok   kernel signatures: %d kernels, all have a signature of the right length" % len(ar), file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
