"""GUI-R4f2 (GUI planner rev 587, item 3): the IPC page (runtime/fmn_transport_ipc.js) answers the host's ["y"] item (the call ended
at fmn_rx_out_yield after a port output) with call(["cont"]), after that output's subscriber has sent, and before the items that
follow. ipc_yield.mjs drives fmnProgram with a fake firmianaChannel (ipc_host.mjs never sends "y": it delivers port values nested)."""
import json, os

WANT = [["out", 1, "\"a\""], ["call", "port", 2, "\"echo a\""], ["call", "cont"], ["out", 1, "\"b\""], ["call", "port", 2, "\"echo b\""]]


def run_cases(repo, sh):
    """[(ok, line)]"""
    here = os.path.dirname(os.path.abspath(__file__))
    rc, out, err = sh(["node", os.path.join(here, "ipc_yield.mjs"), os.path.join(repo, "runtime", "fmn_transport_ipc.js")], here)
    if rc != 0:
        return [(False, "FAIL ipc yield: exit %d %s" % (rc, err[-400:]))]
    got = [x for x in json.loads(out) if x[0] != "post"]
    if got != WANT:
        return [(False, "FAIL ipc yield: the page's items %s, want %s" % (got, WANT))]
    return [(True, "ok ipc yield (\"y\" answered with call([\"cont\"]) after the subscriber's send)")]
