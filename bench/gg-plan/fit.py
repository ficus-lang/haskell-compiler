#!/usr/bin/env python3
"""fit.py PLANFIT_OUTPUT...: least squares fit of the cost constants of Gourdon.Plan (GG-PLAN).

Per stage: ns = ka * SUM_A + kb * SUM_B + kc * UNITS over the pages (non-negative, columns that are all zero are left out);
stage 7 (filling and counting a page): ns = kp * BYTES. Prints the constants and, per input, the estimated and the measured
total, and the error of the largest pages."""
import sys
import numpy as np


def nnls(X, y):
    """Least squares with the columns whose weight comes out negative dropped, until none is."""
    cols = list(range(X.shape[1]))
    while True:
        k = np.linalg.lstsq(X[:, cols], y, rcond=None)[0]
        if (k >= 0).all() or len(cols) == 1:
            out = np.zeros(X.shape[1]); out[cols] = np.maximum(k, 0)
            return out, None
        cols = [c for c, v in zip(cols, k) if v >= 0] or [cols[0]]

rows = []
for path in sys.argv[1:]:
    for line in open(path):
        w = line.split()
        if len(w) >= 7:
            rows.append((path, int(w[0]), int(w[1]), int(w[2]), float(w[3]), float(w[4]), float(w[5]), float(w[6])))
names = ["D1", "D2", "plain", "C1", "C2", "A", "B", "page"]
K = {}
for s in range(8):
    r = [x for x in rows if x[3] == s]
    if s == 7:
        X = np.array([[x[2]] for x in r]); y = np.array([x[7] for x in r])
    else:
        X = np.array([[x[5], x[6], x[4]] for x in r]); y = np.array([x[7] for x in r])
    used = [j for j in range(X.shape[1]) if X[:, j].any()]
    k = np.zeros(X.shape[1])
    if used:
        k[used] = nnls(X[:, used], y)[0]
    K[s] = k
    est = X @ k
    big = np.argsort(-y)[:20]
    err = np.abs(est[big] - y[big]) / np.maximum(y[big], 1)
    print(f"{names[s]:5s} k={np.round(k, 3).tolist()}  total est/meas {est.sum()/1e6:.1f}/{y.sum()/1e6:.1f} ms  "
          f"largest-20 mean rel err {err.mean():.2f}")
# per page: estimated and measured cost, the 10 most costly pages of each file
for path in sys.argv[1:]:
    pages = {}
    for x in rows:
        if x[0] != path:
            continue
        s = x[3]; k = K[s]
        e = k[0] * x[2] if s == 7 else k[0] * x[5] + k[1] * x[6] + k[2] * x[4]
        p = pages.setdefault(x[1], [0, 0]); p[0] += e; p[1] += x[7]
    top = sorted(pages.items(), key=lambda kv: -kv[1][1])[:10]
    print(path, "pages", len(pages), "est/meas total ms %.0f/%.0f" % (sum(v[0] for v in pages.values()) / 1e6, sum(v[1] for v in pages.values()) / 1e6))
    print("  top pages est/meas ms:", " ".join("%.0f/%.0f" % (v[0] / 1e6, v[1] / 1e6) for _, v in top))
