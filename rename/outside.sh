#!/bin/bash
# rename/outside.sh [--apply] [--ws DIR]
# INTEG-37: the rename to Firmiana of what the gates and the compiler share OUTSIDE this repository. Dry run by default.
# DIR is the workspace (default: the directory that holds this checkout). The rules are in rename/outside.py.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
exec python3 -I "$here/outside.py" "$@"
