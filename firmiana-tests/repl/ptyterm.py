"""ptyterm.py: a program on a pseudo-terminal, with expect (WIN-D4b1). No third party module."""
import fcntl, os, pty, re, select, signal, struct, subprocess, termios, time

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[=>]|\x1b\][^\x07]*\x07")


def plain(s):
    return ANSI.sub("", s.replace("\x1bE", "\n")).replace("\r\n", "\n").replace("\r", "")


class Term:
    """cmd runs with a controlling terminal of cols x rows. `seen` is everything it printed, `mark` where the last expect ended."""

    def __init__(self, cmd, env, cwd, cols=200, rows=50):
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

        def child():
            os.setsid()
            fcntl.ioctl(0, termios.TIOCSCTTY, 0)

        self.p = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, env=env, cwd=cwd, preexec_fn=child, close_fds=True)
        os.close(slave)
        self.seen = ""
        self.mark = 0

    def pump(self, timeout):
        r, _, _ = select.select([self.master], [], [], timeout)
        if not r: return False
        try:
            d = os.read(self.master, 65536)
        except OSError:
            return False
        if not d: return False
        self.seen += d.decode("utf-8", "replace")
        return True

    def expect(self, pattern, timeout=60):
        """The text (terminal controls removed) after the last mark up to the end of the match; None on a timeout."""
        end = time.time() + timeout
        rx = re.compile(pattern, re.S)
        while True:
            m = rx.search(plain(self.seen[self.mark:]))
            if m:
                text = plain(self.seen[self.mark:])
                self.mark = len(self.seen)
                return text[:m.end()]
            left = end - time.time()
            if left <= 0: return None
            self.pump(min(left, 0.2))
            if self.p.poll() is not None:
                while self.pump(0.2): pass
                m = rx.search(plain(self.seen[self.mark:]))
                if m:
                    text = plain(self.seen[self.mark:]); self.mark = len(self.seen); return text[:m.end()]
                return None

    def send(self, s):
        os.write(self.master, s.encode("utf-8"))

    def interrupt(self):
        """Ctrl+C as the terminal sends it (the character; the line discipline or the program turns it into SIGINT)"""
        self.send("\x03")

    def wait(self, timeout=30):
        end = time.time() + timeout
        while self.p.poll() is None and time.time() < end:
            self.pump(0.1)
        while self.pump(0.1): pass
        return self.p.poll()

    def rest(self):
        """what came after the last mark, as text"""
        while self.pump(0.2): pass
        t = plain(self.seen[self.mark:]); self.mark = len(self.seen); return t

    def close(self):
        if self.p.poll() is None:
            self.p.kill(); self.p.wait()
        try: os.close(self.master)
        except OSError: pass
