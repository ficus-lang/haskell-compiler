"""noise.py -- the noise limit and the CPU time columns of run.py (BENCH-FAIR8).

A run is noisy when the CPU that other processes used during it is more than limit_pct of one core, over its wall time.
The limit for a case on one thread (or with no thread count) is --noise (5%); for a case on t > 1 threads it is
max(--noise, PER_THREAD_PCT * t): 5% at 2, 8% at 4, 16% at 8, 24% at 12, 32% at 16 with the default. A program on t cores
runs t times as much of the machine, and a fixed 5% of one core marks nearly every 8 thread run noisy.

CPU time of a run is the user + system time of the child's rusage (GNU time and the program it waited for); cores busy
is that divided by the wall time (also for a case timed by its kernel).
"""
import statistics

PER_THREAD_PCT = 2.0
NOISE_TICKS = 2       # /proc/stat truncates each counter: smaller differences mean nothing


def limit_pct(noise, threads):
    """percent of one core that others may use during a run of a case on `threads` (None: no thread count)"""
    if not threads or threads <= 1:
        return noise
    return max(noise, PER_THREAD_PCT * threads)


def is_noisy(others_ms, wall_ms, limit, tick_ms):
    return others_ms > max(limit / 100 * wall_ms, NOISE_TICKS * tick_ms)


def cpu_fields(samples, cpu):
    """the row fields cpu_ms and cores_busy: medians over the clean runs, over all runs when none is clean.
    `cpu` holds (cpu ms, wall ms) of each sample, in the same order"""
    used = [c for s, c in zip(samples, cpu) if not s["noisy"]] or cpu
    return {"cpu_ms": round(statistics.median(c for c, _ in used), 1),
            "cores_busy": round(statistics.median(c / w for c, w in used), 2)}
