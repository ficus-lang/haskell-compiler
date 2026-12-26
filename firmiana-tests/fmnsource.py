"""fmnsource.py -- fix/elm-strict: a .elm module follows Elm 0.19.3, so test programs written by the runners and generators that
use Firmiana (an overlay module: Vector, Float32, Int8..Word64, Bitwise64, Concurrent; or Firmiana syntax: a `where` block of members,
derive or constraints, `[a]` types, negative literal patterns, binary or underscored number literals, names with a leading
underscore, dotted import aliases) are written as .fmn files.  Standard library only.

  is_firmiana(text)        True when the module text uses Firmiana (comments and strings are ignored)
  file_name(name, text) a module file name (.elm or .fmn) with .fmn when the text uses Firmiana, else .elm
  rename(files)         a {file name: text} dict with those names changed
  main_of(names)        "Main.fmn" when it is among the names, else "Main.elm"
The check was validated against the compiler (bin/elmficES1: Elm's syntax error with the .fmn hint, or MODULE NOT FOUND) on every
tracked test module; it also takes the Firmiana syntax error cases (their text fails in both modes)."""
import re

OVERLAY = r"(Vector|Float32|Float64|Int8|Int16|Int32|Int64|Word8|Word16|Word32|Word64|Bitwise64|Concurrent|FmnOverlay\w*)"


def _strip(src):
    src = re.sub(r"\{-.*?-\}", "", src, flags=re.S)
    src = re.sub(r'"""(.|\n)*?"""', '""', src)
    src = re.sub(r'"([^"\\\n]|\\.)*"', '""', src)
    src = re.sub(r"'([^'\\\n]|\\.)+'", "'c'", src)
    return re.sub(r"--[^\n]*", "", src)


def is_firmiana(text):
    s = _strip(text)
    return bool(re.search(r"^import\s+" + OVERLAY + r"\b", s, re.M)
                or re.search(r"\bwhere\b", s)                                  # members, derive, constraints
                or re.search(r"(?m)^\s*[a-z_]\w*\s*:[^\n=]*\[", s)            # [a] list type in an annotation
                or re.search(r"(?m)^\s+-\d[\d.]*\s*->", s)                    # negative literal pattern
                or re.search(r"(?<![\w.])(0b[01]|\d+_\d)", s)                 # binary literal, underscores
                or re.search(r"(?<![\w.])_[A-Za-z0-9_]", s)                   # leading underscore name
                or re.search(r"(?m)^import\s+[\w.]+\s+as\s+[A-Z]\w*\.[A-Z]", s))   # dotted alias


def file_name(name, text):
    if text is None or not name.endswith((".elm", ".fmn")): return name
    return name[:-4] + (".fmn" if is_firmiana(text) else ".elm")


def rename(files):
    return {file_name(n, t): t for n, t in files.items()}


def main_of(names):
    return "Main.fmn" if "Main.fmn" in names else "Main.elm"
