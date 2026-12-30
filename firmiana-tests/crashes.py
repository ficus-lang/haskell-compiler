"""INTEG-40B: a program that ends by a signal, or with status 124 (time), 134 (abort) or 139 (segmentation fault), did not run to its end. A step
that compares two builds must not call two equal crashes "the same"."""

# the programs that end so on purpose: directory under firmiana-tests -> (the statuses allowed, the reason)
BY_DESIGN = {
    "guide/d-regex-budget": ((-6, 134), "the example shows the abort of a regular expression that exceeds its step budget"),
}


def crashed(rel, status):
    """whether STATUS (of subprocess: negative for a signal) of the program in the directory REL is a crash nobody asked for"""
    return (status < 0 or status in (124, 134, 139)) and status not in BY_DESIGN.get(rel, ((), ""))[0]
