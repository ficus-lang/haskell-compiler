"""string_names.py FILE... -- decision 7 for a module that is not translated yet: its type `Name` is String. The module keeps its
signatures only, so that the literals at `Name` in other modules can be type checked."""
import re, sys

for path in sys.argv[1:]:
    text = open(path).read()
    head = text[:text.index("\n\n\n")]
    out = [re.sub(r"\bName\(\.\.\)", "Name", head), "import T5Assumed", "", "", "type alias Name =", "    String", ""]
    out += [l for l in re.findall(r"^import .*$", text, re.M) if "T5Assumed" not in l][:0]
    for block in re.split(r"\n\n\n+", text)[1:]:
        if re.match(r"type (?!Name\b)", block): out += ["", block.rstrip(), ""]
        for sig in re.findall(r"^([a-z]\w*) :(.*(?:\n .*)*)\n\1\b", block, re.M):
            out += ["", "%s :%s" % sig, "%s =" % sig[0], "    T5Assumed.value ()", ""]
    imports = [l for l in re.findall(r"^import .*$", text, re.M) if "T5Assumed" not in l]
    out[1:1] = ["", "", *imports]
    open(path, "w").write("\n".join(out))
