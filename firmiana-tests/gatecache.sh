#!/bin/sh
# gatecache.sh stats | clear | versions TOOL...   (GATES-speed; the cache itself is firmiana-tests/gatecache.py, see its header)
#   stats      entries and size of the store ($GATECACHE_DIR, else <workspace>/results/gatecache); notes GATES_NOCACHE=1
#   clear      remove the store (every case then runs again)
#   versions   the toolchain lines that go into the keys: absolute path and first line of --version
exec python3 "$(dirname "$0")/gatecache.py" "$@"
