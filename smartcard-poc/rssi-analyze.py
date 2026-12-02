#!/usr/bin/env python3
"""Summarise an rssi-walk run: per-position RSSI distribution, and how a
threshold on the median of the last N samples would classify each position."""
import sys, statistics as st, os

run = sys.argv[1]
samples = []
for line in open(os.path.join(run, "samples.tsv")):
    t, v = line.strip().split("\t")
    if v != "NA":
        samples.append((int(t), int(v)))
phases = {}
for line in open(os.path.join(run, "markers.tsv")):
    t, kind, name = line.strip().split("\t")
    phases.setdefault(name, {})[kind] = int(t)

order = [n for n in phases]
print(f"{'position':<11} {'n':>3} {'min':>5} {'p10':>5} {'med':>5} {'p90':>5} {'max':>5}")
per = {}
for name in order:
    s, e = phases[name].get("start"), phases[name].get("end")
    if s is None or e is None:
        continue
    vals = [v for t, v in samples if s + 2000 <= t <= e]   # skip 2 s settling
    per[name] = vals
    if not vals:
        print(f"{name:<11}   0  (no samples: disconnected?)"); continue
    q = sorted(vals)
    pct = lambda p: q[min(len(q) - 1, int(p * len(q)))]
    print(f"{name:<11} {len(q):>3} {q[0]:>5} {pct(.1):>5} {st.median(q):>5.0f} {pct(.9):>5} {q[-1]:>5}")

# Rolling median-of-N decision quality per threshold.
N = int(sys.argv[2]) if len(sys.argv) > 2 else 3
print(f"\nPass rate of 'median of last {N} samples >= T' per position:")
ths = list(range(-50, -86, -5))
print(f"{'position':<11} " + " ".join(f"{t:>5}" for t in ths))
for name, vals in per.items():
    wins = [st.median(vals[i - N:i]) for i in range(N, len(vals) + 1)] or ([st.median(vals)] if vals else [])
    row = [f"{100 * sum(w >= t for w in wins) / len(wins):>4.0f}%" if wins else "   - " for t in ths]
    print(f"{name:<11} " + " ".join(row))
