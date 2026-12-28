#!/usr/bin/env python3
"""Tests of the independent checker of the Rc pass (Firmiana.Mono.RcCheck): fault injection.

  python3 firmiana-tests/rccheck_faults.py --elm bin/elmficNN --elm-home H [--only a,b] [--sample F --seed S]

Every `dup` and `drop` that the pass inserts is needed (the counts are exact), so removing any single one of them must be reported
by the checker. For each example the program is compiled with `--rc` and FIRMIANA_RC_MUTATE=n for n = 0, K, 2K, ... (--sample F --seed S: a random
fraction F of the sites, fixed seed); the compiler must fail with a message that starts with "rc check:". Exit status 1 when a mutated program is accepted.

S4: the same for the reset/reuse operations (FIRMIANA_RC_MUTATE=rK): removal of a drop specialization (MSpec), of the token of one, of a
reuse (MReuse) and of a token free (MFreeTok). There are few of them, so they are ALWAYS tested in full, also with --sample (the sample
covers only the dup/drop sites; STAGE4-PLAN 14: sample 0.05, seed 1).

S6 (FIRMIANA_RC_MUTATE=sK), also always in full: a take whose index is changed (the placeholder it leaves could be seen) and an owning call
of a function value turned into an ordinary call (the function is never consumed). The example `fbip` has them; `vec` (V1) has the
takes of `Vector.update` (elements with references).

R2b (FIRMIANA_RC_MUTATE=vK and uK), also always in full: v removes the dup that keeps the root of a borrowed view (a call head, a kernel's
borrowed field view) alive across an owned argument of the same call, with the drop after the call (Rc.rcMutateView); u swaps the leaf
ranges of two variables of the same class in an unpack (Rc.rcMutateUnpack). `rcroots` has both kinds.

REUSE-2 2a (FIRMIANA_RC_MUTATE=nK), also always in full: the faults in the drop specializations of nested patterns (Rc.rcMutateTree):
an inner specialization removed, an inner cell taken off its parent's list, a variable bound to the wrong cell, two tokens of different
size classes exchanged, an MFreeTok of such a branch removed. The program reusetree has every one of them.

REUSE-2 2c (FIRMIANA_RC_MUTATE=iK), also always in full: two variables of the same class in one drop specialization (MSpec) exchange their
field indices (Rc.rcMutateIndex): the counts balance, but each variable stands for the other's field.

REUSE-2 2c, keep lists (FIRMIANA_RC_MUTATE=kK and cK), also always in full: k puts a field on the keep list of a reuse that its cell does not
hold; c claims the header of another constructor, replaces a kept argument, or binds a kept variable again (Rc.rcMutateKeep).

REUSE-2 2e, late arms (FIRMIANA_RC_MUTATE=lK), also always in full: the drop of a scrutinee is specialized before the arms are chosen or in an
arm that still uses it, or a variable of a late arm gets a second count (Rc.rcMutateLate).

REUSE-2 2f, passed tokens (FIRMIANA_RC_MUTATE=fK), also always in full: a call does not get its token, or gets one that is freed already, or goes to a
function without a token parameter; a token parameter has another size class, or is freed before its use (Rc.rcMutateToken).

PERF-borrow (FIRMIANA_RC_MUTATE=dK), also always in full: the owner of a lent view (a field of a record, a pattern variable) is dropped
before the call that reads the view instead of after it (Rc.rcMutateDrop), a use after free with balanced counts. `borrowpath` has them.

READ-ORDER (FIRMIANA_RC_MUTATE=oK and qK), also always in full: o makes a fault in a read that was moved before the use that consumes its
value (it crashes, has an index without a test, reads another variable, is evaluated twice or in one branch only: Firmiana.Mono.ReadOrderCheck),
q puts a moved read back behind that use (Firmiana.Mono.ReadOrderFault). `readorder` has them. NEST-1: also a read in front of the binding of its
variable, and an evaluation left out that is not that of a path. `nestupd` has them. REV-2: a read with an earlier one in it that reads itself, or
is moved in front of the earlier one. `readorder-review/Another` has them.

CLO-RET 2 (FIRMIANA_RC_MUTATE=wK), also always in full: the faults in the closures that return slots (Firmiana.Mono.UnboxClosureCheck.slotsMutate):
a closure with the number of another type or the worker of another closure, a tag or two slots wrong in `unflat` or `box`, slots that are
dup'd, `unflat` of something that is not a call of a function value. Version C (Firmiana.Mono.UnboxVersionC): the `unflat` of
another type where the slots are a result or are matched. The program slots has every one of them.

VEC-REC (FIRMIANA_RC_MUTATE=aK), also always in full: a wrong take of an element (Rc.rcMutateTake, Firmiana.Mono.TakeCheck): the update that ends it
is at another index, at a variable bound again, of another vector, or of a changed one; the range test around it lets an index out of
range through. `takeset` has them.

STR-4 (FIRMIANA_RC_MUTATE=bK), also always in full: a wrong `++` that consumes an operand (Rc.rcMutateGrow): the count is lost, the other operand or both
are consumed, the consumed variable is dropped again or is the other operand too. eK (slice 3, Rc.rcMutateGrowOwn): the parameter that it takes is borrowed by its signature,
dropped first or counted once more, in the function or at a call; String.join that takes its list; slice 4: a tuple or a record of which `++` takes a part, also where it is taken apart. `strgrow` has them.

INLINE-1 (FIRMIANA_RC_MUTATE=jK), also always in full: a count taken from a variable that only names a top level value and has none (Rc.rcMutateConst):
a use that consumes it without the count, or a drop. `constlet` has them.

E1p (FIRMIANA_RC_MUTATE=pK), also always in full: the faults at a leaf split site (Rc.rcMutateSplit): a field dropped twice, the drop of an
unused field skipped (a leak), a field moved and also read from the struct after the unpack. The removal kinds above already reach a
split's MUnpack. SPLIT programs (`dir/Module`, after the default list) are tested with the p kind only: they are the programs whose
splits matter (docs/E1P-DESIGN.md), and their many Array/Dict dup/drop sites are the same as in the default list's programs.

GATES-speed: -j J (default $RCFAULTS_JOBS, else 4) compiles J mutants at once, each in its own copy of the project, in batches of
the next J site numbers, and its own reflink copy of ELM_HOME (the compiler holds a lock in ELM_HOME: with one home the compiles
mostly wait for each other); the results are taken in site order and the batch past the last site is discarded, so the output, the
counts and the sample (the random numbers are drawn in the same order) are those of the serial run (-j 1)."""
import argparse, os, random, subprocess, sys, shutil, tempfile
from concurrent.futures import ThreadPoolExecutor
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
SPLIT = ["e1p/H1Helper", "e1p/H2HelperFull", "e1p/H3CallerLive", "e1p/H4TwoLevel", "e1p/H5Nested", "e1p/H6DictUpd", "e1p/H7Closure", "effects/G17b",
         "effects/G17bFields", "effects/R1Partial"]
READS = ["nestupd", "readorder-review/Another", "readorder-review/AnotherLet"]      # NEST-1: the moved reads only (o, q), as SPLIT; its dup/drop sites are of the kinds in the other programs
DEFAULT = ["fib", "lists", "acc", "clo", "dict", "letnum", "str2", "inl", "clos", "vecself", "recfn", "known14", "known15", "known16", "rcroots", "rcalias", "lazyrc", "borrowpath", "reusetree", "readorder", "slots", "takeset", "strgrow", "constlet"]      # rcroots, rcalias: R2b findings 1 to 3; lazyrc: the kernels of Lazy (LAZY-1a); known14..16: worker programs of the unboxed results (W7a); recfn: calls of functions in record fields (issues 01, 02); inl: the output of Firmiana.Mono.Inline (S7); clos: the twins of Firmiana.Mono.Twin (S7 part 3)


def compile_mutant(elm, home, work, mod, n, prefix="", homes=None):
    if homes: home = homes.get(work, home)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_RC_MUTATE=prefix + str(n))
    p = subprocess.run([elm, "make", "src/" + mod, "--output=x.c", "--rc"], cwd=work, env=env, capture_output=True, text=True, timeout=300)
    return p.returncode, p.stdout + p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only", default=",".join(DEFAULT + READS + SPLIT)); ap.add_argument("--sample", type=float, default=1.0, help="fraction of the sites to test (1.0: all)"); ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("-j", type=int, default=int(os.environ.get("RCFAULTS_JOBS", "4")), help="mutants compiled at once (default $RCFAULTS_JOBS, else 4)")
    a = ap.parse_args()
    J = max(1, a.j)
    pool = ThreadPoolExecutor(J)
    hroot = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"), prefix="rcf-homes-")
    homes_list = [a.elm_home] + [os.path.join(hroot, "h%d" % k) for k in range(1, J)]
    for h in homes_list[1:]: subprocess.run(["cp", "-r", "--reflink=auto", a.elm_home, h], check=True)
    elm = os.path.abspath(a.elm)
    bad = total = 0
    for name in a.only.split(","):
        work = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
        d, _, one = name.partition("/")          # dir/Module: that program of a directory, split faults only
        dst = os.path.join(work, d)
        shutil.copytree(os.path.join(HERE, d), dst, ignore=shutil.ignore_patterns("elm-stuff"))
        mod = one + ".fmn" if one else sorted(f for f in os.listdir(os.path.join(dst, "src")) if f.endswith((".fmn", ".elm")))[0]
        caught = missed = 0
        n = 0
        rc0, text0 = compile_mutant(elm, a.elm_home, dst, mod, 10**9)      # no such site: only a program that compiles gets this far
        if "there is no dup or drop number" not in text0:
            print("%-8s skipped: does not compile with --rc (%s)" % (name, text0.strip().splitlines()[0][:80])); continue
        rng = random.Random(a.seed)
        reuse_n = 0
        split_n = 0
        tree_n = 0
        read_n = 0
        index_n = 0
        keep_n = 0
        late_n = 0
        pass_n = 0
        slots_n = 0
        take_n = 0
        grow_n = 0
        const_n = 0
        dsts = [dst]           # one project copy per parallel compile (made after the first compile: elm-stuff is warm)
        for k in range(1, J):
            dsts.append(os.path.join(work, "j%d" % k, d)); shutil.copytree(dst, dsts[-1])
        homes = dict(zip(dsts, homes_list))
        for prefix in (("o", "q") if name in READS else ("p",) if one else ("", "r", "s", "p", "v", "u", "d", "n", "o", "q", "i", "k", "c", "l", "f", "w", "a", "b", "e", "j")):
            def sites():       # the site numbers to try, in order (the sample draws one random number per site, as before)
                n = 0
                while True:
                    if not (prefix == "" and a.sample < 1.0 and rng.random() >= a.sample): yield n
                    n += 1
            it = sites(); done = False
            while not done:
                batch = [next(it) for _ in range(J)]
                futs = [pool.submit(compile_mutant, elm, a.elm_home, dsts[i], mod, n, prefix, homes) for i, n in enumerate(batch)]
                for n, f in zip(batch, futs):
                    rc, text = f.result()
                    if done: continue
                    if any(t in text for t in ("there is no dup or drop number", "there is no reset or reuse number", "there is no S6 site number",
                                               "there is no split fault number", "there is no view root number", "there is no lent view number", "there is no unpack swap number", "there is no tree fault number", "there is no moved read", "there is no field index fault number", "there is no kept field fault number", "there is no late arm fault number", "there is no passed token fault number", "there is no closure slots fault number", "there is no take fault number", "there is no string growth fault number", "there is no string owner fault number", "there is no constant fault number")): done = True; continue
                    if rc != 0 and "rc check:" in text: caught += 1
                    else:
                        missed += 1; print("MISSED %s: removing %ssite %d was accepted (exit %d) %s" % (name, prefix, n, rc, text[-200:]))
                    if prefix in ("r", "s", "v", "u", "d"): reuse_n += 1
                    if prefix == "n": tree_n += 1
                    if prefix in ("o", "q"): read_n += 1
                    if prefix == "i": index_n += 1
                    if prefix in ("k", "c"): keep_n += 1
                    if prefix == "l": late_n += 1
                    if prefix == "f": pass_n += 1
                    if prefix == "w": slots_n += 1
                    if prefix == "a": take_n += 1
                    if prefix in ("b", "e"): grow_n += 1
                    if prefix == "j": const_n += 1
                    if prefix == "p": split_n += 1
        total += caught + missed; bad += missed
        print("%-8s %d mutations (%d reset/reuse/S6/root/unpack/lent, %d split, %d tree, %d read, %d index, %d keep, %d late, %d passed, %d slots, %d take, %d growth, %d constant): %d caught, %d missed" % (name, caught + missed, reuse_n, split_n, tree_n, read_n, index_n, keep_n, late_n, pass_n, slots_n, take_n, grow_n, const_n, caught, missed), flush=True)
        shutil.rmtree(work, ignore_errors=True)
    shutil.rmtree(hroot, ignore_errors=True)
    print("total %d mutations, %d missed" % (total, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
