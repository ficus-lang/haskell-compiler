#!/bin/sh
# AL-3: the stress loop of firmiana-tests/t1c3r (as firmiana-tests/al1c/stress.sh) with the binary of this branch, for the job al3
T1C3R_BIN=${T1C3R_BIN:-elmficAL3} T1C3R_RUNS=${T1C3R_RUNS:-20} exec sh firmiana-tests/t1c3r/nq.sh
