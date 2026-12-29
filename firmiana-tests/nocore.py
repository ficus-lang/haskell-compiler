"""INTEG-40B: no core dump of a program a test expects to crash. RLIMIT_CORE=1: Linux then starts no core_pattern helper (with 0 it still starts
systemd-coredump, which logs each crash). KEEP_CORES=1 leaves the limit as it is, as in gates.sh, which sets it for every step."""
import os, resource


def limit():
    """for this process and its children; a preexec_fn too"""
    if os.environ.get("KEEP_CORES"): return
    hard = resource.getrlimit(resource.RLIMIT_CORE)[1]
    if hard: resource.setrlimit(resource.RLIMIT_CORE, (1, hard))
