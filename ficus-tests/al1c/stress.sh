#!/bin/sh
# AL-1c: the stress loop of ficus-tests/t1c3r (as ficus-tests/al1b/stress.sh) with the binary of this branch, for the job al1c (since INTEG-36 that of integ/dec36)
T1C3R_BIN=${T1C3R_BIN:-elmficINTEG36} T1C3R_RUNS=${T1C3R_RUNS:-20} exec sh ficus-tests/t1c3r/nq.sh
