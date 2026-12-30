#!/usr/bin/env python3
"""warmup.py -- untimed CPU work at the start of a set, until its speed is steady (BENCH-SET5-REDO).

Seen in BENCH-SET5: a set starts after quiet.sh has waited for an idle machine, and its first second of runs was slow
(morphic cfold: 13 runs at 51 ms, then 34; gate8: the first run 1358 ms, the others about 1140), CPU time as much as wall
time. Likely the processor is not yet at speed after the idle time; NOT verified (on a busy machine there is no such
ramp to see). So the times of the chunks are kept in the results (environment.warmup): slow first groups there confirm
it, equal ones say the cause is another and this warm-up does not help.

Chunks of fixed work; the median of each group of GROUP chunks (about 0.4 s); steady when the last GROUPS medians are
within TOL of each other. At least MIN_S, at most MAX_S: a slow phase that stays flat for longer than MIN_S passes as
steady (the one seen lasts about a second).
Tests: python3 -B bench/harness/test_warmup.py
"""
import statistics, time

GROUP, GROUPS, TOL = 25, 4, 0.03
MIN_S, MAX_S = 5.0, 60.0


def chunk():
    """ms of one piece of work"""
    t, x = time.perf_counter(), 0
    for i in range(600000):
        x += i & 7
    return (time.perf_counter() - t) * 1e3


def medians(times):
    return [statistics.median(times[i:i + GROUP]) for i in range(0, len(times), GROUP)]


def steady(times):
    if len(times) < GROUP * GROUPS:
        return False
    last = medians(times[-GROUP * GROUPS:])
    return max(last) - min(last) <= TOL * min(last)


def warm(min_s=MIN_S, max_s=MAX_S, work=chunk, clock=time.monotonic):
    times, t0 = [], clock()
    while True:
        times.append(work())
        seconds = clock() - t0
        done = seconds >= min_s and steady(times)
        if done or seconds >= max_s:
            break
    return {"seconds": round(seconds, 1), "steady": done, "chunks": len(times),
            "first_ms": [round(x, 1) for x in times[:GROUP]], "group_median_ms": [round(x, 2) for x in medians(times)]}


def line(w):
    return "warm-up: %.1f s, %s; chunk medians %.1f ms at the start, %.1f ms at the end" % (
        w["seconds"], "steady" if w["steady"] else "NOT steady at the limit", w["group_median_ms"][0],
        w["group_median_ms"][-1])
