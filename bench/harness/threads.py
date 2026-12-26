"""threads.py -- run a case on N cores (CLBG-fix).

Every run is pinned to N logical CPUs, one per physical core first, so a program without a thread
option is held to N cores too. On top of that each language gets its own setting:

    haskell   +RTS -N<n> -RTS          (appended to the command)
    c         OMP_NUM_THREADS=<n>      (a program with its own option takes "{threads}" in its cmd)
    rust      RAYON_NUM_THREADS=<n>    (other pools count the CPUs they are pinned to)
    fmn     FMN_WORKERS=<n>, 0 for one core (0: everything on the loop thread)

A rust case may give `pool_min`: a program that waits inside its own pool deadlocks with a pool of
one; it gets the larger pool and is still pinned to n cores.
"""
import glob, os


def cpu_order():
    """the CPUs this process may use: first one of each physical core, then their siblings"""
    allowed = sorted(os.sched_getaffinity(0))
    seen, first, rest = set(), [], []
    for c in allowed:
        top = "/sys/devices/system/cpu/cpu%d/topology/" % c
        key = tuple(open(top + f).read().strip() for f in ("physical_package_id", "core_id"))
        (rest if key in seen else first).append(c)
        seen.add(key)
    return first + rest


def cpus(n):
    order = cpu_order()
    if not 1 <= n <= len(order):
        raise ValueError("threads %d: this process may use %d CPUs" % (n, len(order)))
    return set(order[:n])


def apply(lang, n, cmd, env, pool_min=1):
    """the command and the environment of a run of `lang` on n cores"""
    cmd, env = list(cmd), dict(env)
    if lang == "haskell":
        cmd += ["+RTS", "-N%d" % n, "-RTS"]
    elif lang == "c":
        env["OMP_NUM_THREADS"] = str(n)
    elif lang == "rust":
        env["RAYON_NUM_THREADS"] = str(max(n, pool_min))
    elif lang == "firmiana":
        env["FMN_WORKERS"] = str(n if n > 1 else 0)
    elif lang is not None:
        raise ValueError("unknown lang %r" % lang)
    return cmd, env
