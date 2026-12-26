#!/bin/sh
# AL-1c: the stress loop of firmiana-tests/t1c3r (as firmiana-tests/al1b/stress.sh) with the binary of this branch, for the job al1c (since INTEG-37 that of integ/dec37b)
T1C3R_BIN=${T1C3R_BIN:-elmficINTEG37e} T1C3R_RUNS=${T1C3R_RUNS:-20} exec sh firmiana-tests/t1c3r/nq.sh
