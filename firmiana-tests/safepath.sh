# sourced, with SP_REPO = the repository: SAFE = $FIRMIANA_SAFE, else $SP_REPO/firmiana-tools/safe, else the workspace's tools/safe
# (see safepath.py; POSIX sh)
_sp_repo=$(cd "$SP_REPO" && pwd)
if [ -n "${FIRMIANA_SAFE:-}" ]; then SAFE=$(realpath "$FIRMIANA_SAFE")
elif [ -x "$_sp_repo/firmiana-tools/safe" ]; then SAFE=$_sp_repo/firmiana-tools/safe
elif [ -x "$_sp_repo/../tools/safe" ]; then SAFE=$(cd "$_sp_repo/.." && pwd)/tools/safe
else echo "safe not found: set FIRMIANA_SAFE, or restore firmiana-tools/safe ($_sp_repo)" >&2; SAFE=/nonexistent/safe; fi
export FIRMIANA_SAFE=$SAFE
