# T5-A6: which recursion overflows. In a project directory:
#   GHCRTS=-K256k gdb -batch -x ovfstack.py --args BIN make src/Main.elm --output=x.c
# Stops at the first throwToSelf (threadStackOverflow throws StackOverflow there), walks the thread's stack chunks and
# prints the return frames by symbol (with source lines for modules built with -g). x86_64, GHC 9.10 layouts.
import collections, re, gdb

def zdec(s):
    t = {"zz": "z", "zi": ".", "zm": "-", "zd": "$", "zq": "'", "zu": "_", "zh": "#", "ZC": ":", "ZZ": "Z", "ZL": "(", "ZR": ")", "ZM": "[", "ZN": "]", "zp": "+", "zg": ">", "zl": "<", "ze": "=", "zb": "|", "zv": "%", "zt": "*", "za": "&", "zn": "!", "zc": "^", "zs": "/"}
    return re.sub("z[a-z]|Z[A-Z]", lambda m: t.get(m.group(0), m.group(0)), s)

def word(a):
    return int.from_bytes(gdb.selected_inferior().read_memory(a, 8), "little")

cache = {}
def sym(a):
    if a not in cache:
        s = gdb.execute("info symbol 0x%x" % a, to_string=True)
        if " in section .text" not in s:
            cache[a] = None
        else:
            name = zdec(s.split(" in section")[0].split(" + ")[0].strip())
            name = re.sub(r"^(elm-0\.19\.3-inplace-firmiana|[a-z][\w-]*-[\d.]+-(inplace|[0-9a-f]{4,}))_", "", name)
            l = gdb.find_pc_line(a)
            where = " (%s:%d)" % (re.sub(r".*/(compiler|builder|terminal)/src/", "", l.symtab.filename), l.line) if l.symtab and l.line and l.symtab.filename.endswith(".hs") else ""
            cache[a] = name + where
    return cache[a]

def frames(tso):
    stack, out, n = word(tso + 24), [], 0
    while stack and n < 4000:
        n += 1
        size = int.from_bytes(gdb.selected_inferior().read_memory(stack + 8, 4), "little")
        sp, end = word(stack + 16), stack + 24 + size * 8
        raw = bytes(gdb.selected_inferior().read_memory(sp, end - sp))
        nxt = 0
        for i in range(0, len(raw), 8):
            v = int.from_bytes(raw[i:i + 8], "little")
            if 0x400000 <= v < 0x10000000:
                s = sym(v)
                if s is None: continue
                if "underflow_frame" in s:
                    nxt = int.from_bytes(raw[i + 8:i + 16], "little"); break
                if s.startswith("stg_enter"):        # [stg_enter, closure]: name the closure (the thunk of a thunk chain)
                    try: s = "entering: %s" % sym(word(int.from_bytes(raw[i + 8:i + 16], "little") & ~7))
                    except gdb.error: pass
                out.append(s)
        stack = nxt
    return out

gdb.execute("set debuginfod enabled off"); gdb.execute("set pagination off"); gdb.execute("set confirm off"); gdb.execute("set print thread-events off")
for s in ("SIGVTALRM", "SIGPIPE", "SIG34", "SIGUSR1", "SIGUSR2"):
    try: gdb.execute("handle %s nostop noprint pass" % s, to_string=True)
    except gdb.error: pass
gdb.execute("break throwToSelf")
gdb.execute("run", to_string=True)
try:
    tso = int(gdb.parse_and_eval("(unsigned long)$rsi"))
    f = frames(tso)
    print("T5A6 frames: %d" % len(f))
    print("T5A6 most frequent:")
    for s, c in collections.Counter(f).most_common(14): print("  %6d %s" % (c, s))
    print("T5A6 innermost:")
    for s in f[:30]: print("    " + s)
    print("T5A6 outermost:")
    for s in f[-12:]: print("    " + s)
    gdb.execute("kill")
except gdb.error as e:
    print("T5A6: no overflow (%s)" % e)
