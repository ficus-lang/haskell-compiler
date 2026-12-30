"""INTEG-40C: rules of the identity steps. A program that does not compile is never "identical": two compilers that both fail have compared
nothing. It is a failure, unless the program is meant to be refused, is named here and the new compiler's words are that refusal (a crash or a
set-up fault is the same on both sides too). Read by t1a/run.py, t1c2/run.py, iterb_identity.py and itere_identity.py."""
import importlib.util, json, os

HERE = os.path.dirname(os.path.abspath(__file__))

# meant to be refused: the program as the tool names it -> words of the report the new compiler must give
MEANT = {
    # the specializer's limit: polymorphic recursion through a `comparable` variable, whose types grow without end
    "grow1": "cannot specialize",
    "grow2": "cannot specialize",
    "grow4": "cannot specialize",
}


def meant(name, said):
    return name in MEANT and MEANT[name] in said


def give_elm_json(project):
    """a folder without an elm.json (lazy1) gets the one lazy1/run.py writes for its own runs"""
    path = os.path.join(project, "elm.json")
    if os.path.exists(path): return
    spec = importlib.util.spec_from_file_location("lazy1_run", os.path.join(HERE, "lazy1", "run.py"))
    lazy1 = importlib.util.module_from_spec(spec); spec.loader.exec_module(lazy1)
    with open(path, "w") as f: json.dump(lazy1.ELM_JSON, f, indent=4)
