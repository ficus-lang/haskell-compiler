#!/bin/sh
# AL-1b: the stress loop of firmiana-tests/t1c3r (as firmiana-tests/al2/stress.sh) with the binary of this branch, for the job al1b
T1C3R_BIN=${T1C3R_BIN:-elmficAL1B} T1C3R_RUNS=${T1C3R_RUNS:-20} exec sh firmiana-tests/t1c3r/nq.sh
