#!/usr/bin/env python3
"""trace.py -- where the time of a farmed count goes (MT-MEASURE).

  trace.py ONE_THREAD.trace [N:WORKERS.trace ...]      outputs of `pagetrace` with FIC_WORKERS=0 and with N workers

For each run with workers, speed-up = N * serial * filled * even cost, where the parts lost are
  serial   time outside the farm (tables before it, last terms after it), all on the loop thread
  idle     workers without a piece inside the farm: nothing queued for them (pinned pieces, the ordered window)
  cost     the same pieces take longer beside each other (clock rate, shared caches and memory, SMT)
Then the schedules, simulated with the one-thread piece times (cost of a piece unchanged, no overhead). "pinned" is
Farm.fic on today's placement: piece i on worker i mod N, 24 under way, the next one started when the oldest is merged.
  today               an await is a message to the ended piece's worker, read between turns; a turn runs all it has queued
  inbox after each    FIC_MT_BUDGET 1 in effect: the inbox is read after every piece
  at once             an await of an ended piece needs no answer from its worker
  shared              pieces are not pinned: any free worker takes the next one
"""
import heapq, sys


def read(path):
    phase, pieces = {}, []
    with open(path) as f:
        count = f.readline().strip()
        for line in f:
            w = line.split()
            if w and w[0] == "phase":
                phase[w[1]] = float(w[2])
            elif w and w[0] == "piece":
                pieces.append((float(w[3]), float(w[4]), float(w[2])))     # start, end, spawned
    return count, phase, pieces


def pinned(cost, n, window, direct, whole_turn):
    """The end of the farm with piece i on worker i mod n. `direct`: an await of an ended piece is answered at once;
    else (fic_mt_ops.h) it goes to the inbox of the piece's worker, which reads it only between two turns.
    `whole_turn`: a turn runs every queued piece (the budget of 64 steps is never reached), else one piece."""
    m = len(cost)
    inbox, queue, idle = [[] for _ in range(n)], [[] for _ in range(n)], [True] * n
    done, asked, heap, seq = [False] * m, [False] * m, [], 0
    END, TURN = 0, 1

    def event(t, kind, x):
        nonlocal seq
        seq += 1
        heapq.heappush(heap, (t, kind, seq, x))

    def post(k, item, t):
        inbox[k].append(item)
        if idle[k]:
            idle[k] = False
            event(t, TURN, k)

    def ask(i, t):                      # the loop thread awaits piece i; True: answered now
        if direct:
            asked[i] = True
            return done[i]
        post(i % n, ("await", i), t)
        return False

    def answered(i, t):                 # piece i is merged: the next piece starts, the next await
        nonlocal started
        while True:
            if started < m:
                post(started % n, ("spawn", started), t)
                started += 1
            i += 1
            if i == m or not ask(i, t):
                return

    started = min(window, m)
    for i in range(started):
        post(i % n, ("spawn", i), 0.0)
    ask(0, 0.0)
    last = 0.0
    while heap:
        t, kind, _, x = heapq.heappop(heap)
        last = max(last, t)
        if kind == END:
            done[x] = True
            if asked[x]:
                answered(x, t)
            continue
        items, inbox[x] = inbox[x], []
        for what, i in items:
            if what == "spawn":
                queue[x].append(i)
            elif done[i]:
                answered(i, t)
            else:
                asked[i] = True
        if queue[x]:
            run = queue[x] if whole_turn else queue[x][:1]
            queue[x] = queue[x][len(run):]
            for i in run:
                t += cost[i]
                event(t, END, i)
            event(t, TURN, x)
        elif inbox[x]:
            event(t, TURN, x)
        else:
            idle[x] = True
    return last


def shared(cost, n, window):
    free, merged, end = [0.0] * n, [0.0] * len(cost), 0.0
    for i, c in enumerate(cost):
        ready = merged[i - window] if window and i >= window else 0.0
        t = max(heapq.heappop(free), ready) + c
        heapq.heappush(free, t)
        end = max(end, t)
        merged[i] = end
    return end


def waste(pieces, n, end):
    """MT-F2: idle worker time of the farm in ms, split: while a spawned piece waited to start behind a busy worker (an idle
    worker could have taken it), and while no spawned piece waited (the window, the ordered merge, the last pieces)"""
    ev = []
    for a, b, s in pieces:
        ev += [(s, 0, 1), (a, 0, -1), (a, 1, 0), (b, -1, 0)]
    ev.sort()
    t, run, queued, waiting, nothing = ev[0][0], 0, 0, 0.0, 0.0
    for at, dr, dq in ev + [(end, 0, 0)]:
        idle = max(0, n - run)
        could = min(idle, queued)
        waiting += could * (at - t)
        nothing += (idle - could) * (at - t)
        t, run, queued = at, run + dr, queued + dq
    return waiting, nothing


def main():
    count, p1, pieces1 = read(sys.argv[1])
    cost = [b - a for a, b, _ in pieces1]
    before, after = p1["ready"] - p1["begin"], p1["end"] - p1["merged"]
    total = p1["end"] - p1["begin"]
    work = sum(cost)
    print("one thread: count %s, %d pieces, total %.0f ms: before %.1f, pieces %.0f, merge and switches %.1f, after %.1f"
          % (count, len(cost), total, before, work, total - before - after - work, after))
    s, acc, marks = sorted(cost, reverse=True), 0.0, []
    for k in (1, 8, 24, 100):
        marks.append("%d: %.1f%%" % (k, 100 * sum(cost[:k]) / work))
    print("the first pieces' share of the work: %s; longest piece %.1f ms (number %d), median %.2f ms"
          % (", ".join(marks), s[0], cost.index(s[0]), s[len(s) // 2]))
    for arg in sys.argv[2:]:
        n, path = arg.split(":", 1)
        n = int(n)
        c, p, pieces = read(path)
        if c != count:
            print("FAIL %s: count %s, not %s" % (path, c, count))
            sys.exit(1)
        t = p["end"] - p["begin"]
        farm = p["merged"] - p["ready"]
        busy = sum(b - a for a, b, _ in pieces)
        per = [0.0] * n
        for i, (a, b, _) in enumerate(pieces):
            per[i % n] += b - a
        head = pieces[0][1] - p["ready"]
        print("%2d workers: total %.0f ms, speed-up %.2f; serial %.1f%% of the time, idle %.1f%% of the workers' farm time, "
              "pieces cost %.2f times one thread's; pinned (FIC_MT_PIN=1): busiest worker %.0f ms, least busy %.0f; piece 0 ends %.0f ms into the farm"
              % (n, t, total / t, 100 * (t - farm) / t, 100 * (1 - busy / (n * farm)), busy / work, max(per), min(per), head))
        w, z = waste(pieces, n, p["merged"])
        print("   idle worker time %.0f ms: %.0f ms (%.0f%%) while a spawned piece waited behind a busy worker, %.0f ms while none waited; "
              "farm %.0f ms, with that work shared about %.0f ms" % (w + z, w, 100 * w / (w + z), z, farm, farm - w / n))
    print("simulated speed-up (one-thread piece costs, no overhead):")
    print("| workers | today | inbox read after each piece | await answered at once | both | both, window 4N | shared, window 24 | shared, window 4N | shared, no window |")
    print("|---|---|---|---|---|---|---|---|---|")
    fixed = total - work        # stays on the loop thread
    for n in (1, 2, 4, 6, 8, 12, 16):
        r = [pinned(cost, n, 24, False, True), pinned(cost, n, 24, False, False), pinned(cost, n, 24, True, True),
             pinned(cost, n, 24, True, False), pinned(cost, n, 4 * n, True, False), shared(cost, n, 24), shared(cost, n, 4 * n), shared(cost, n, 0)]
        print("| %d | %s |" % (n, " | ".join("%.2f" % (total / (fixed + x)) for x in r)))


main()
