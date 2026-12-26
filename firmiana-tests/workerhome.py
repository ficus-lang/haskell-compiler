"""workerhome.py -- one ELM_HOME per worker thread (GATES-speed). Standard library only.

The compiler holds a lock in ELM_HOME while it builds: workers of one harness that share a home mostly wait for each other
(four compiles at once: 1.9 s with one home, 0.9 s with one each; docs/GATES-SPEED.md section 4). Homes(base) gives each
thread of a pool its own reflink copy of base (cp -r --reflink=auto: no space until a file is rewritten), made the first
time that thread asks; cleanup() removes them.

  wh = workerhome.Homes(home)
  ex.submit(wh.wrap(one), case, elm, home)     # the argument equal to `home` becomes this thread's copy
  ...; wh.cleanup()
or, where the home is not an argument:  env = dict(os.environ, ELM_HOME=wh.get())
WORKERHOME=0 turns it off (every thread gets base, as before).
"""
import os, shutil, subprocess, tempfile, threading


class Homes:
    def __init__(self, base):
        self.base = base
        self.off = os.environ.get("WORKERHOME") == "0"
        self._tl = threading.local()
        self._lock = threading.Lock()
        self._root = None
        self._n = 0

    def get(self):
        if self.off: return self.base
        h = getattr(self._tl, "home", None)
        if h: return h
        with self._lock:
            if self._root is None:
                self._root = tempfile.mkdtemp(prefix="workerhomes-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
            self._n += 1; h = os.path.join(self._root, "h%d" % self._n)
        subprocess.run(["cp", "-r", "--reflink=auto", self.base, h], check=True)
        self._tl.home = h
        return h

    def wrap(self, fn):
        def run(*args, **kw):
            h = self.get()
            return fn(*[h if isinstance(a, str) and a == self.base else a for a in args], **kw)
        return run

    def cleanup(self):
        if self._root and not os.environ.get("KEEP"): shutil.rmtree(self._root, ignore_errors=True)
