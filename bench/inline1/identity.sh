# identity.sh: the identity steps of INLINE-1 against the build of integ/dec38, the branch it starts from (nq step run:bench/inline1/identity.sh).
# As plain steps of a job they compare with the merge base with `ficus`, and INTEG-38's own differences (repaired in fix/post56) would show too.
#   [BIN=elmficINLINE1] [IDREF_DIR=DIR] sh bench/inline1/identity.sh        a reference that is not in IDREF_DIR is built there
R=$(cd "$(dirname "$0")/../.." && pwd)
export BIN=${BIN:-elmficINLINE1} IDREF_BRANCH=377471ef7 IDREF_DIR=${IDREF_DIR:-/home/gordon/claude-tmp/inline1/refs}
bad=0
for steps in "dx0 iterbid itereid" "t1a t1c2" "e1p-identity a3b-identity"; do bash "$R/firmiana-tests/gates.sh" --steps "$steps" || bad=1; done
exit $bad
