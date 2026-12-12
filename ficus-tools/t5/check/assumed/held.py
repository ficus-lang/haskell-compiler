"""held.py SRC -- functions that keep their signature and lose their body in the check of the whole compiler: those whose types the
compiler does not work out in reasonable time (check/issues/let-time), and those that take the compiler's own String apart, which
is an opaque String here (string_names.py). Prints what it changed."""
import os, re, sys

SLOW = [("Compiler.Ficus." + m, f) for m, fs in [
    ("JsElab.Expr", "letCopies"),
    ("Mono.CGen.Helpers", "genHelper"),
    ("Mono.Hoist", "hoistProgram search node"),
    ("Mono.HoistCheck", "hoistCheck"),
    ("Mono.IterState", "stateProgramWith"),
    ("Mono.Known", "finalPlan tryExpandIter iterCase iterInlineOnce tryExpand trySpecialize copyFamilyWith"),
    ("Mono.ListFuse", "mkEnv"),
    ("Mono.Spec.Expr", "genClone specExpr specPat appliedFn specWorker"),
    ("Mono.Spec.Inference", "deadByMembers determinedByMembers"),
    ("Mono.Spec.Members", "derivedAt etaMember"),
    ("Mono.Spec.Phases", "workerFn"),
    ("Mono.Unbox", "unboxProgram"),
] for f in fs.split()]
APART = [("Compiler.Json.String", "fromStringUnsafe"), ("Compiler.Elm.String", "fromName")]

for module, name in SLOW + APART:
    path = os.path.join(sys.argv[1], module.replace(".", "/") + ".fic")
    if not os.path.exists(path): continue
    text = open(path).read()
    new = re.sub(r"(?m)^(%s :.*(?:\n .*)*)\n%s\b.*(?:\n(?: .*)?)*?(?=\n\n\n|\Z)" % (name, name), lambda m: m.group(1) + "\n%s =\n    Debug.todo \"held back\"" % name, text)
    if new == text: sys.exit("held.py: %s.%s not found" % (module, name))
    open(path, "w").write(new)
    print("without its body (%s): %s.%s" % ("slow to check" if (module, name) in SLOW else "String taken apart", module, name))
