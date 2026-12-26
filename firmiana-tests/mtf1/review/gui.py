#!/usr/bin/env python3
"""MT-F1 review: gui/src/GvAwait.fmn in firmiana-tests/t1c4r/gui.py's loop (the stub host of hostrx): await on the program thread, whole and
sliced (FMN_WASM_YIELD_STEPS=1: items are held), and a stop with awaits under way; then a second run.

  python3 firmiana-tests/mtf1/review/gui.py --elm B --elm-home H --fixed [--runs 3] [--keep DIR]"""
import atexit, importlib.util, os, shutil, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); T = os.path.join(HERE, "..", "..", "t1c4r")
spec = importlib.util.spec_from_file_location("t1c4r_gui", os.path.join(T, "gui.py"))
G = importlib.util.module_from_spec(spec); spec.loader.exec_module(G)
G.HERE = tempfile.mkdtemp(prefix="mtf1rev-gui-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")); atexit.register(shutil.rmtree, G.HERE, True)
shutil.copytree(os.path.join(T, "gui"), os.path.join(G.HERE, "gui"), ignore=shutil.ignore_patterns("elm-stuff"))
shutil.copy(os.path.join(HERE, "gui", "src", "GvAwait.fmn"), os.path.join(G.HERE, "gui", "src"))
open(os.path.join(G.HERE, "gui", "c", "gr.c"), "w").write("typedef int gv_no_externs;\n")      # GvAwait has no C of its own
GO = G.START0 + "send go 1\nloop greedy 60000\nstop\n"
CUT = "".join(G.START0 + "send go 1\nloop greedy %d\nstop\n" % ms for ms in (7, 30, 55))
G.CASES = [
    dict(name="GvAwait", app="GvAwait", flavours=["asan", "tsan"], workers=[0, 1, 4], steps=["", "1"], stops=1, script=GO, want=["wrong 0"], timed=True),
    dict(name="GvCut", app="GvAwait", flavours=["asan", "tsan"], workers=[1, 4], steps=["", "1"], stops=4, script=CUT + GO, want=["wrong 0"], timed=False),
]
if __name__ == "__main__":
    G.main()
