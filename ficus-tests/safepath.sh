# sourced, with SP_REPO = the repository: SAFE = $FICUS_SAFE, else $SP_REPO/ficus-tools/safe, else the workspace's tools/safe
# (see safepath.py; POSIX sh)
_sp_repo=$(cd "$SP_REPO" && pwd)
if [ -n "${FICUS_SAFE:-}" ]; then SAFE=$(realpath "$FICUS_SAFE")
elif [ -x "$_sp_repo/ficus-tools/safe" ]; then SAFE=$_sp_repo/ficus-tools/safe
elif [ -x "$_sp_repo/../tools/safe" ]; then SAFE=$(cd "$_sp_repo/.." && pwd)/tools/safe
else echo "safe not found: set FICUS_SAFE, or restore ficus-tools/safe ($_sp_repo)" >&2; SAFE=/nonexistent/safe; fi
export FICUS_SAFE=$SAFE
