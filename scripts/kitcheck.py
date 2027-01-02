#!/usr/bin/env python3
"""kitcheck.py KIT -- RELEASE-2: looks at a packed kit (.tar.gz, .zip or an unpacked folder) before it goes to anyone.
  links    every relative link of a .md file, and every `docs/..`, `share/..`, `bin/..` name in one, is in the kit; anchors exist
  names    no file name or text has the old names ("ficus", "ficcus") or anything for testers
  paths    no text and no binary holds a path of this computer
Exit 1 on a finding. It also prints, not as findings, the other absolute build paths that binaries hold."""
import os, re, sys, tarfile, tempfile, zipfile

OLD = re.compile(rb"ficus|ficcus", re.I)
TESTERS = re.compile(rb"\btesters?\b", re.I)
# made by the person who uses the kit, so not in it
USER_MADE = ("share/firmiana/llvm-mingw", "share/firmiana/wasi-sdk")


def local_paths():
    """what marks a path of the computer that built the kit: its home folder and the workspace of the checkout"""
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    marks = {"claude-tmp", "FiccusDevel"}
    # the home folder of a GitHub runner is nobody's: a Haskell binary built there names it, and it is listed, not a finding
    for d in () if os.environ.get("GITHUB_ACTIONS") else (os.path.expanduser("~"), os.path.dirname(root)):
        if len(d) > 5 and d.count(os.sep) >= 2: marks.add(d)
    return [m.encode() for m in sorted(marks)]


def unpack(kit, into):
    if os.path.isdir(kit): return kit
    if kit.endswith(".zip"):
        with zipfile.ZipFile(kit) as z: z.extractall(into)
    else:
        with tarfile.open(kit) as t: t.extractall(into, filter="data")
    top = os.listdir(into)
    return os.path.join(into, top[0]) if len(top) == 1 else into


def outside_fences(text):
    out, fence = [], False
    for line in text.split("\n"):
        if line.lstrip().startswith("```"): fence = not fence; out.append(""); continue
        out.append("" if fence else line)
    return out


def anchors(path):
    """the anchors GitHub gives the headings of a Markdown file"""
    seen, out = {}, set()
    for line in outside_fences(open(path, encoding="utf-8").read()):
        m = re.match(r"#{1,6}\s+(.*?)\s*#*$", line)
        if not m: continue
        head = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m.group(1)).replace("`", "")
        slug = re.sub(r"[^\w\- ]", "", head.strip().lower()).replace(" ", "-")
        n = seen.get(slug, 0); seen[slug] = n + 1
        out.add(slug if n == 0 else "%s-%d" % (slug, n))
    return out


def check_links(root, rel, bad):
    path = os.path.join(root, rel)
    for n, line in enumerate(outside_fences(open(path, encoding="utf-8").read()), 1):
        for target in re.findall(r"\]\(([^)\s]+)\)", line):
            if re.match(r"[a-z]+:", target): continue
            file, _, anchor = target.partition("#")
            there = os.path.normpath(os.path.join(os.path.dirname(path), file)) if file else path
            if not os.path.exists(there): bad.append("%s:%d: link to %s, which is not in the kit" % (rel, n, target))
            elif anchor and there.endswith(".md") and anchor not in anchors(there):
                bad.append("%s:%d: no anchor #%s in %s" % (rel, n, anchor, file or rel))
        for name in re.findall(r"`((?:docs|share|bin)[/\\][\w./\\-]+)`", line):
            name = name.replace("\\", "/").rstrip("/.")
            if name.startswith(USER_MADE): continue
            if not any(os.path.exists(os.path.join(root, name + ext)) for ext in ("", ".exe")):
                bad.append("%s:%d: names %s, which is not in the kit" % (rel, n, name))


def main():
    if len(sys.argv) != 2: sys.exit(__doc__)
    marks = local_paths()
    bad, others, files = [], set(), 0
    with tempfile.TemporaryDirectory() as tmp:
        root = unpack(sys.argv[1], tmp)
        for where, dirs, names in os.walk(root):
            dirs.sort()
            for n in sorted(names):
                path = os.path.join(where, n); rel = os.path.relpath(path, root).replace(os.sep, "/"); files += 1
                name = rel.encode()
                if OLD.search(name) or re.search(rb"tester", name, re.I): bad.append("%s: the file's name" % rel)
                data = open(path, "rb").read()
                text = b"\0" not in data[:8192]
                for mark in marks:
                    i = data.find(mark)
                    if i >= 0: bad.append("%s: a path of this computer: %r" % (rel, data[max(0, i - 30):i + 50]))
                for pattern, what in ((OLD, "the old name"),) + (((TESTERS, "a word for testers"),) if text else ()):
                    hits = [m.start() for m in pattern.finditer(data)]
                    if hits:
                        i = hits[0]
                        bad.append("%s: %s, %d times: %r" % (rel, what, len(hits), data[max(0, i - 30):i + 50]))
                if not text:
                    for m in re.finditer(rb"(?<![\w.])(?:/home/|/Users/|/build/|[A-Z]:\\Users\\)[\w.-]+(?:[/\\][\w.-]+)?", data):
                        others.add("%s: %s" % (rel, m.group().decode("latin-1")))
                if n.endswith(".md"): check_links(root, rel, bad)
    for line in sorted(others): print("kitcheck: build path in a binary (not of this computer): " + line)
    for line in bad: print("kitcheck: FAIL " + line)
    print("kitcheck: %s: %d files, %d findings" % (os.path.basename(sys.argv[1]), files, len(bad)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
