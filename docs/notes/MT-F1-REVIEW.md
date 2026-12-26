# MT-F1 review: the await of fmn_mt_await.h

Branch review/mt-f1 from cf37225d; nothing of perf/mt-f1 is changed. Binary bin/elmficMTF1. **Verdict: merge.** No fault in the new await.

**Why it holds.** The list head goes from pushes to CLOSED once and never back, so a push either is in the chain that the exchange takes
(woken by the end) or fails and wakes itself; a stale top cannot match again. The exit value is marked shared and stored before the
release of the state and of the exchange; every reader comes through the acquire of the list, or is on the home thread. The record is
held by the ending code and by the awaiting task, so the sweep cannot take it between the state and the close. Every fact that a waiter
can learn from another thread comes through its inbox or through CLOSED, and CLOSED goes through the inbox too: so the order rule also
holds over a third process, and the immediate return on the home thread is safe. A waiter can only leave an await by its wake or by a kill
(root gone for ever), so no epoch is needed. An exhaustive model (1 to 3 waiters, a kill; sequentially consistent) found no lost or
second wake, no early read, no wrong order, balanced counts; without the order rule it fails.

**Found on the way, both older than MT-F1 (921cf155 has them), neither blocks the merge**

1. Low. `runtime/fmn_mt_deliver.h` `fmn_mt_do_ekill` (and FMN_BIND_KILL of fmn_sched.h) leaves `q->mbox`. Order: q waits in await; its
   wake is delivered (a mail in q's mailbox); the EKILL behind it in the same batch clears root and stack; the killer's thread drops the last
   count of q's id and frees the mail, a cell that never crossed, onto its own free list. Not a use after free: the cell is adopted by
   another thread's pool (V8WakeKill: 200 foreign cells a run at 8 workers). Fix: give the mailbox up there, as fmn_mt_proc_done does
   (tried on the generated C: 0 foreign cells).
2. Low, FMN_CHECK builds only. FMN_BIND_KILL of a process of another domain on the same thread drops its root and stack without
   FMN_MT_DOM_PUSH_OF(q): false owner faults (V2E2Kill). Fix in Firmiana.Mono.MtSched: push and pop around it (tried: 0 faults).

**Both fixed on perf/mt-f1b (MT-F1b).** `fmn_mt_do_ekill` and FMN_BIND_KILL give up the mailbox of the killed process; in MT programs
FMN_BIND_KILL does its drops in the domain of that process (Firmiana.Mono.MtSched). The same-thread path of finding 1 was real too: V10SameKill
found 224 to 300 foreign cells a run on elmficMTF1. A self kill leaves the mailbox alone, but nothing depends on it: the kill clears the
stack, so the process ends after it (D-fx-6; JavaScript's Scheduler keeps the stack and goes on), and its end gives the mailbox up.
Plain Elm cannot write a self kill (no task gets its own id), so V9SelfKill is compared with FMN_WORKERS=0 only. The cases run in the
gate step mtf1 (`run.py --gate`), V2 and V8 with FMN_CHECK too; V8 and V10 also count foreign cells, with a counter-proof.

**Cases** (`firmiana-tests/mtf1/review`): run.py V1 to V8 (O2, TSan, ASan+UBSan, FMN_CHECK, delays, FMN_WORKERS 1 2 8 16), gui.py (await on the
program thread of a .gui, also sliced, with stops). V1Chain without the order rule loses messages.

**Not checked**: a weakly ordered CPU (x86-64 only; TSan checks the happens-before), Windows on a real machine (Wine only), speed.
