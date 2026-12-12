#!/usr/bin/env python3
"""T1c-3 (docs/notes/T1C-3.md): the scheduler fix (fic_sched_step gives a unique task's value to the callback, no second count) on the
Vector programs, before (--ref) and after (--elm).

  [nice -n 10 taskset -c 2,3] python3 ficus-tools/t1c3_vec_bench.py --elm B --ref R --elm-home H --out DIR [--runs 5]

Programs: targets/vec (fannkuch, hamvec, nbody, sieve, spectral), targets/scaled (fannkuch_vec, sieve_vec, hamvec) and two made here
that pass a Vector through a task chain (TaskVecSet: Task.andThen over Vector.set, n steps; TaskVecLoop: a Process.sleep 0 loop that
writes the vector each turn). Each is compiled ST (--rc), the C of both binaries compared (lines that differ), built gcc -O2
-ffp-contract=off (and once with -DFIC_STATS for vec_copy), run --runs times alternating under a 4 GB cgroup; outputs must agree.
Writes DIR/t1c3_vec_bench.json."""
import argparse, difflib, json, os, re, shutil, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
RT = os.path.join(os.path.dirname(REPO), "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
TASKVECSET = """module TaskVecSet exposing (main)

import Process
import Task exposing (Task)
import Vector exposing (Vector)


step : Int -> Vector Int -> Task Never (Vector Int)
step i v =
    if i >= 2000 then
        Task.succeed v

    else
        Task.succeed (Vector.set (modBy 1000 i) i v) |> Task.andThen (step (i + 1))


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( (), Task.perform (\\v -> Debug.log (String.fromInt (Vector.foldl (+) 0 v)) ()) (step 0 (Vector.initialize 200000 identity)) )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""
TASKVECLOOP = """module TaskVecLoop exposing (main)

import Process
import Task exposing (Task)
import Vector exposing (Vector)


loop : Int -> Vector Int -> Task Never (Vector Int)
loop i v =
    if i >= 300 then
        Task.succeed v

    else
        Process.sleep 0 |> Task.andThen (\\_ -> loop (i + 1) (Vector.set i (i * 3) v))


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( (), Task.perform (\\v -> Debug.log (String.fromInt (Vector.foldl (+) 0 v)) ()) (loop 0 (Vector.initialize 200000 identity)) )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def sh(cmd, **kw):
    p = subprocess.run(cmd, capture_output=True, text=True, **kw)
    return p.returncode, p.stdout, p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--out", required=True); ap.add_argument("--runs", type=int, default=5)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    progs = []
    for d in ["vec/fannkuch", "vec/hamvec", "vec/nbody", "vec/sieve", "vec/spectral", "scaled/fannkuch_vec", "scaled/sieve_vec", "scaled/hamvec"]:
        src = os.path.join(REPO, "targets", d, "src")
        progs.append((d, os.path.join(REPO, "targets", d), sorted(f for f in os.listdir(src) if f.endswith(".fic"))[0]))
    for name, text in (("TaskVecSet", TASKVECSET), ("TaskVecLoop", TASKVECLOOP)):
        p = os.path.join(tmp, name); os.makedirs(os.path.join(p, "src"))
        json.dump(ELM_JSON, open(os.path.join(p, "elm.json"), "w"))
        open(os.path.join(p, "src", name + ".fic"), "w").write(text)
        progs.append((name, p, name + ".fic"))
    env = dict(os.environ, ELM_HOME=a.elm_home, FICUS_MT="0", TZ="UTC")
    rows = []
    for name, proj, main_file in progs:
        work = os.path.join(tmp, "w_" + name.replace("/", "_")); shutil.copytree(proj, work, ignore=shutil.ignore_patterns("elm-stuff"))
        cs, exes, stats = {}, {}, {}
        for tag, b in (("ref", a.ref), ("new", a.elm)):
            shutil.rmtree(os.path.join(work, "elm-stuff"), ignore_errors=True)
            out = os.path.join(work, tag + ".c")
            rc, o, e = sh([os.path.abspath(b), "make", "src/" + main_file, "--output=" + out, "--rc"], cwd=work, env=env)
            if rc != 0: print("FAIL compile %s %s: %s" % (name, tag, (o + e)[-300:])); break
            cs[tag] = open(out).read().splitlines()[1:]
            exes[tag] = os.path.join(work, tag)
            for ex, extra in ((exes[tag], []), (exes[tag] + "_st", ["-DFIC_STATS"])):
                rc, o, e = sh(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", *extra, "-I", RT, out, "-o", ex, "-lm", "-pthread"])
                if rc != 0: print("FAIL build %s %s: %s" % (name, tag, e[-300:])); break
            rc, o, e = sh(CAP + [exes[tag] + "_st"], env=env, timeout=900)
            m = re.findall(r"FIC_STATS: .*vec_copy (\d+)", e); stats[tag] = int(m[-1]) if m else None
        if len(exes) < 2: continue
        diff = sum(1 for l in difflib.unified_diff(cs["ref"], cs["new"], lineterm="", n=0) if l[:1] in "+-" and l[:3] not in ("+++", "---"))
        times = {"ref": [], "new": []}; outs = {}
        for i in range(a.runs):
            for tag in (("ref", "new") if i % 2 == 0 else ("new", "ref")):
                t0 = time.time(); rc, o, e = sh(CAP + [exes[tag]], env=env, timeout=900); times[tag].append(time.time() - t0)
                outs.setdefault(tag, (rc, o, e.replace("\r", "")))
        agree = outs["ref"] == outs["new"]
        r = {"program": name, "c_lines_differ": diff, "ref_s": statistics.median(times["ref"]), "new_s": statistics.median(times["new"]),
             "vec_copy_ref": stats.get("ref"), "vec_copy_new": stats.get("new"), "outputs_agree": agree}
        r["ratio"] = r["new_s"] / r["ref_s"] if r["ref_s"] else None
        rows.append(r)
        print("%-20s C lines differ %3d  ref %.3f s  new %.3f s  new/ref %.3f  vec_copy %s -> %s%s" % (
            name, diff, r["ref_s"], r["new_s"], r["ratio"], r["vec_copy_ref"], r["vec_copy_new"], "" if agree else "  OUTPUTS DIFFER"))
        sys.stdout.flush()
    json.dump(rows, open(os.path.join(a.out, "t1c3_vec_bench.json"), "w"), indent=1)
    shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
