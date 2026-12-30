# the cases whose stdout order depends on how the threads interleave the domains (several domains log): compared as a multiset of lines.
# Read by t1c3/run.py and csplit/run.py.
INTERLEAVED = {"T1aDeadlock", "T1aKill", "T1aMailbox", "T1aOrder", "T1c2Lazy", "T1c2Move"}
