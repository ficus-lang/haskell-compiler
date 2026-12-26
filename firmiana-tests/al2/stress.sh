#!/bin/sh
# AL-2: the stress loop of firmiana-tests/t1c3r (ThreadSanitizer, ASan+UBSan, O2 with random delays) for the job al2:
#   BIN=elmficAL2 nq/submit.sh al2 WORKTREE COMMIT ... run:firmiana-tests/al2/stress.sh        20 runs of a case instead of 60
T1C3R_BIN=${T1C3R_BIN:-elmficAL2} T1C3R_RUNS=${T1C3R_RUNS:-20} exec sh firmiana-tests/t1c3r/nq.sh
