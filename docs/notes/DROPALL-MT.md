# DROPALL-MT: the abort of FMN_DROP_ALL with workers (23 Dec 2026)

`firmiana-tests/strideguard/mt.fmn` built with `-DFMN_DROP_ALL` stopped with "free of an object that is not live (double free)" when it ran on
workers (PT-1-REVIEW finding 3, REUSE-2-REVIEW question 2). There was no double free. The fault was in the diagnostic, not in the counts, the
crossing walk or the generated C.

**Cause.** `runtime/fmn_rt.h`, `fmn_reg_grow` / `fmn_reg_add` / `fmn_reg_del`: the registry of live objects is one table for the program, and
every thread changed it without a lock (`fmn_mt_alloc.h`, `fmn_mt_free.h`, `fmn_vector_regrow`). Two threads that took one slot, or an
entry written while another thread grew the table, lost an entry; the free of that object then found nothing. T1C-1.md had this as limit 5
("single-thread only"), and T1c-3's workers made it reachable.

**Evidence**, C of `elmficHead` (39db560a), `mt.fmn`:

| build | 0 workers | 1 | 2 to 4 |
|---|---|---|---|
| `-O2 -DFMN_DROP_ALL` | 20 of 20 clean | 1 of 20 stops | 60 of 60 stop |
| ASan, no pool, `FMN_DROP_ALL` | clean | 4 of 5 stop | 5 of 5 stop (4 workers) |
| `FMN_CHECK`, and ASan with `FMN_CHECK`, without `FMN_DROP_ALL` | clean | clean | clean, owner faults 0, live 0 |

One worker is enough because the loop thread allocates too. ThreadSanitizer reports races in the three functions above (and in the `free` of
the old table), in nothing else.

**Fix.** `runtime/fmn_mt_dropall.h`: add and delete under a short lock, as FMN_CHECK's owner registry has. fmn_rt.h includes it in an
FMN_MT group inside `#ifdef FMN_DROP_ALL`: the text of an ST program is the same byte for byte, and an MT program without `FMN_DROP_ALL` is the
same after the preprocessor.

**Tests.** `runtime/test_dropall_mt.c` (gate step runtime; gcc, clang, ThreadSanitizer; without the lock 0 of 10 runs pass) and
`firmiana-tests/mtf1/dropall.py` (gate step mtf1: `mt.fmn` and F8Reuse, and `mt.fmn` without the lock, which must stop).

The compiler embeds the runtime, so a binary has the fix only when it was built after it. In the C of an older one dropall.py puts the header
in place and says so on its lines.
