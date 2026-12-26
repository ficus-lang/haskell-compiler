#!/bin/bash
# rename/firmiana.sh [--apply] [-v]
# RENAME-F: rename the language Ficus to Firmiana, and the command ficus to fmn, in the tracked files of the checkout this is run IN (the current directory's
# repository, so that a copy taken with `git show` converts an open branch). Dry run by default; --apply edits the files, moves
# paths with `git mv` and stages everything, for one commit. Run from a clean tree. The rules are in rename/firmiana.py; how to
# run it and what is left by hand: docs/notes/RENAME-F.md.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
ROOT=$(git rev-parse --show-toplevel)
exec python3 -I "$here/firmiana.py" "$ROOT" "$@"
