"""string_names.py FILE[:TYPE]... -- decision 7 for a module that is not translated yet: its type TYPE (`Name`) is String. The module
keeps its signatures only, so that the literals at that type in other modules can be type checked."""
import re, sys

for arg in sys.argv[1:]:
    path, name = (arg.split(":") + ["Name"])[:2]
    text = open(path).read()
    head = text[:text.index("\n\n\n")]
    out = [re.sub(r"\b" + name + r"\(\.\.\)", name, head), "import T5Assumed", "", "", "type alias %s =" % name, "    String.String", ""]
    for block in re.split(r"\n\n\n+", text)[1:]:
        if re.match(r"type (?!" + name + r"\b)", block): out += ["", block.rstrip(), ""]
        for sig in re.findall(r"^([a-z]\w*) :(.*(?:\n .*)*)\n\1\b", block, re.M):
            out += ["", "%s :%s" % sig, "%s =" % sig[0], "    T5Assumed.value ()", ""]
    imports = [l for l in re.findall(r"^import .*$", text, re.M) if "T5Assumed" not in l]
    out[1:1] = ["", "", *imports]
    open(path, "w").write("\n".join(out))
