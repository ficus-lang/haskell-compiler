"""clex.py: the top-level items of a C file (enough for generated C, the runtime and `gcc -E` output of them)."""
import re

TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|^[ \t]*#(?:[^\n]*\\\n)*[^\n]*|[{}();=]',
                   re.M | re.S)
COMMENT = re.compile(r'("(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\')|//[^\n]*|/\*.*?\*/|^[ \t]*#(?:[^\n]*\\\n)*[^\n]*', re.M | re.S)
AGGREGATE = re.compile(r'\b(struct|union|enum)(\s+__attribute__\s*\(\(.*\)\))?(\s+\w+)?\s*$', re.S)


def code(text):
    """the item without comments and preprocessor lines"""
    return COMMENT.sub(lambda m: m.group(1) or " ", text).strip()


def items(text):
    """(start, end, body): consecutive items that cover the text; body is the offset of a function's '{' or None.
    A preprocessor line between items is an item of its own (start, end, -1)."""
    start, braces, parens, body, last, top_eq = 0, 0, 0, None, "", False
    seen = 0      # end of the previous token
    for m in TOKEN.finditer(text):
        t = m.group()
        gap = text[seen:m.start()].rstrip()
        if gap: last = gap[-1]
        seen = m.end()
        c = t[0]
        if c == "/":
            continue
        if c in "\"'":
            last = c
            continue
        if c in " \t#":
            if braces == 0 and parens == 0 and not code(text[start:m.start()]):
                yield (start, m.end(), -1)
                start = m.end()
            continue
        done = False
        if c == "(": parens += 1
        elif c == ")": parens -= 1
        elif c == "=":
            if braces == 0 and parens == 0: top_eq = True
        elif c == "{":
            if braces == 0 and parens == 0 and last == ")" and not top_eq:
                head = code(text[start:m.start()])
                if not head.startswith("typedef") and not AGGREGATE.search(head): body = m.start()
            braces += 1
        elif c == "}":
            braces -= 1
            done = braces == 0 and body is not None
        elif c == ";":
            done = braces == 0 and parens == 0
        last = c
        if done:
            yield (start, m.end(), body)
            start, body, top_eq, last = m.end(), None, False, ""
    if start < len(text):
        yield (start, len(text), None)
