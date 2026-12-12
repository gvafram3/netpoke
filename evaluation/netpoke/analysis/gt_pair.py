#!/usr/bin/env python3
"""Paired ground-truth (and baseline) difference, hold arm vs freeze arm, per queue and level. Read-only.
  gt_pair.py RESULTS_DIR PAIRS REPS        PAIRS = comma list of prefix (net_deep -> net_deep_freeze_repN / net_deep_hold_repN)
  gt_pair.py ~/results net_deep,net_shallow,net_p1000,n2 1-5
  gt_pair.py ~/results p3_fqc:holdA,p3_fqc:holdAB 1        (P3: prefix:arm compared with prefix_freeze)
d = (hold - freeze) / freeze * 100 per repetition; with >= 2 repetitions: mean, t-interval 95%, and how many d > 0."""
import re, sys, os, statistics as st
T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365, 8: 2.306, 9: 2.262}
R, pairs, reps = sys.argv[1], sys.argv[2].split(","), sys.argv[3]
a, b = (int(x) for x in reps.split("-")) if "-" in reps else (int(reps), int(reps)); reps = range(a, b + 1)
def parse(f):
    t = open(f, errors="replace").read()
    lv = re.search(r"Actual processing time range: \[([^\]]*)\]", t); gt = re.findall(r"\[test.py\] Groundtruth:\s+\[([^\]]*)\]", t)
    bl = re.findall(r"\[test.py\] Baseline throughput:\s+([0-9.]+)", t)
    if not (lv and gt and bl): return None
    return [int(x) for x in lv.group(1).split(",")], [float(x) for x in gt[-1].split(",")], float(bl[-1])
for p in pairs:
    pre, arm = (p.split(":") + ["hold"])[:2]
    rows = {}
    for r in reps:
        F, H = os.path.join(R, f"{pre}_freeze_rep{r}.log"), os.path.join(R, f"{pre}_{arm}_rep{r}.log")
        if not (os.path.exists(F) and os.path.exists(H)): continue
        f, h = parse(F), parse(H)
        if not (f and h) or f[0] != h[0]: print(f"{pre} rep{r}: unusable or level mismatch"); continue
        rows[r] = (f, h)
    if not rows: print(f"== {pre}_{arm} vs {pre}_freeze: no complete pairs yet"); continue
    lv = next(iter(rows.values()))[0][0]
    print(f"== {pre}_{arm} vs {pre}_freeze: repetitions {sorted(rows)}   d = (hold - freeze)/freeze, %")
    def line(name, ds):
        if len(ds) >= 2:
            m, s = st.mean(ds), st.stdev(ds); hw = T95[len(ds) - 1] * s / len(ds) ** 0.5
            return f"  {name:>9}: mean {m:+6.2f}  95% [{m - hw:+6.2f}, {m + hw:+6.2f}]  d>0 in {sum(x > 0 for x in ds)}/{len(ds)}   per rep " + " ".join(f"{x:+.2f}" for x in ds)
        return f"  {name:>9}: {ds[0]:+6.2f}  (single run)"
    print(line("baseline", [(h[2] - f[2]) / f[2] * 100 for f, h in rows.values()]))
    for i, L in enumerate(lv):
        print(line(f"GT {L} us", [(h[1][i] - f[1][i]) / f[1][i] * 100 for f, h in rows.values()]))
    allv = [(h[1][i] - f[1][i]) / f[1][i] * 100 for f, h in rows.values() for i in range(len(lv))]
    print(f"  all GT levels pooled (descriptive): mean {st.mean(allv):+.2f}%, d>0 in {sum(x > 0 for x in allv)}/{len(allv)}")
