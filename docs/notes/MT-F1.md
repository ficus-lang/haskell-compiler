# MT-F1: await does not wait for the home worker

Branch perf/mt-f1 from integ/dec26 (921cf155). Runtime text of MT programs only. Cause: docs/notes/MT-MEASURE.md section 4 (measure/mt).

**Design** (`runtime/fic_mt_await.h`). `fic_cproc.waiters` is an atomic list, pushed with compare and swap. `fic_conc_end` writes the
exit value, stores the state, exchanges the list for a CLOSED mark, and wakes the waiters, oldest first. **Order rule:** an await that
finds CLOSED does not return at once. It posts the wake to its own thread and blocks, so a message that the process sent before its
end, perhaps still in that inbox, is delivered first. When the process's home is the running thread, await answers at once.
`FIC_MI_AWAIT` and `fic_mt_do_await` are gone.

**Checked**

| question | answer |
|---|---|
| waiter killed while listed | its node keeps a count until the end; the wake goes to its thread, which drops it (as before) |
| kill, then await, from one process | Killed, unless the process ended before the kill arrived (as before) |
| spawn item not delivered | the record exists since the spawn: the await joins the list |
| self await | blocks for ever; T1-D13 ends the program |
| many waiters | a push is O(1) (was a walk); wakes in push order |
| registry sweep | takes only an ended record that nobody else holds; the awaiting task and the ending code hold counts |
| exit value | written once, before the release; atomic counts |
| waiter's count | taken and dropped by its own thread |
| ABA | not possible: the list is taken whole and stays closed |
| teardown with waiters left | after the join the list is closed and only dropped |
| busy count | the wake is counted before the ending worker can go idle; a post to oneself comes from an active thread |
| FIC_WORKERS=0, tcc, WASI | every home is the running thread: nothing is posted |
| FIC_CHECK | 0 faults |

**Tests**: `ficus-tests/mtf1`, gate step `mtf1` (new): 427 runs, 0 failed;
without the order rule 5 of 5 runs lose the message. The 15 steps of the brief pass. t1c3r (4 cases): 144 runs, 0 failed.

**Speed**, before / after; lowest of 3; other jobs were running, so provisional:

| workers | sieve 1e11, s | G cycles | Gourdon 1e17, s | G cycles |
|---|---|---|---|---|
| 1 | 26.63 / 26.88 | 131 / 134 | 28.80 / 28.69 | 144 / 144 |
| 8 | 4.28 / 4.22 | 139 / 138 | 5.47 / 5.02 | 154 / 151 |
| 16 | 4.35 / 4.24 | 146 / 261 | 5.88 / 4.33 | 175 / 219 |

Speed-up at 16: Gourdon 4.9x to 6.6x, sieve 6.1x to 6.3x. The model's ceilings (9.4, 15.0) took a fixed cost per piece. For the sieve
that is false with 16 threads on 8 cores: equal instructions, 2.5 times the L2 misses, no runtime function in the profile.
