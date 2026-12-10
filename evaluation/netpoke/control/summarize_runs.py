#!/usr/bin/env python3
"""
Neutral summary of slowpoke / netpoke experiment logs.  It reports numbers; it does NOT pass or fail anything.

  python3 summarize_runs.py [--out DIR] ~/results/cpu_freeze_rep*.log ~/results/cpu_hold_rep*.log ...

Log files must be named <arm>_rep<N>.log; logs with the same <arm> are grouped as repetitions.
Arms ending in _freeze (Slowpoke: SIGSTOP only) and _hold (NetPoke: SIGSTOP + egress hold) that share a prefix are compared.

Definitions (fixed in advance, see the analysis plan):
  error %  = (predicted - truth) / truth * 100           negative = under-prediction, positive = over-prediction
  Level 0  = the LARGEST optimisation (main.py sweeps the target's processing time upward from its minimum)
  "level mean"  = the average of the single-run errors at one level
  "single run"  = one repetition, one level
  ALL RUNS      = every repetition is used
  CENTRAL 3     = at each level, the 3 repetitions whose error is closest to the median error at that level
                  (the Slowpoke paper keeps "the three data points closest to the median"; its exact rule is not specified,
                   so this is our reading of it - ALL RUNS is always shown beside it)
  RMSE          = root mean square of the per-level errors across the levels of one arm
Paired comparison: repetition k of _freeze is paired with repetition k of _hold. d = |error freeze| - |error hold|, so a
positive d means the hold has the smaller error. The 95% interval uses Student's t with n-1 degrees of freedom. With few
repetitions the interval is wide; read it, do not round it away.
Writes DIR/summary.md, DIR/levels.csv and (if matplotlib exists) DIR/chart_<arm>.png.
"""
import re, sys, os, glob, csv, math, argparse, statistics as st
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from slowlog import parse_log, levels_info, rmse_bias

T975 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365, 8: 2.306, 9: 2.262, 10: 2.228,
        11: 2.201, 12: 2.179, 13: 2.160, 14: 2.145, 15: 2.131, 19: 2.093, 29: 2.045}
def tcrit(df):
    if df in T975: return T975[df]
    ks = [k for k in sorted(T975) if k > df]
    return T975[ks[0]] if ks else 1.96

ap = argparse.ArgumentParser(); ap.add_argument("logs", nargs="*"); ap.add_argument("--out", default=os.path.expanduser("~/results/summary"))
ap.add_argument("--q1-eff", type=float, default=None, help="measured effective CPUs of the target node (e.g. 1.69); adds table 6 (nominal q1=2 vs measured)")
a = ap.parse_args()

runs = {}
for pat in a.logs or [os.path.expanduser("~/results/*.log")]:
    for p in sorted(glob.glob(pat)):
        m = re.match(r"(.*)_rep(\d+)\.log$", os.path.basename(p))
        if not m: continue
        d = parse_log(p); info = levels_info(d)
        if d["finished"]:
            gt, pr = d["final"]["Groundtruth"], d["final"]["Predicted"]; sl = d["final"]["Slowdown"]; partial = False
        else:
            ks = sorted(d["levels"]); gt = [d["levels"][k][0] for k in ks]; pr = [d["levels"][k][2] for k in ks]; sl = [d["levels"][k][1] for k in ks]; partial = True
        if not gt: print(f"(skip {os.path.basename(p)}: no finished level yet)"); continue
        err = [100 * (x - y) / y for x, y in zip(pr, gt)]
        lv = info[0][:len(gt)] if info else [{"p": None, "pct": None}] * len(gt)
        if d.get("capped"): print(f"({os.path.basename(p)}: {d['capped']} capped measurement(s) - throughputs corrected by capped/planned counter)")
        runs.setdefault(m.group(1), []).append({"file": os.path.basename(p), "rep": int(m.group(2)), "gt": gt, "pred": pr, "slow": sl, "err": err,
                                               "base": d["baseline"], "lv": lv, "partial": partial})
if not runs: sys.exit("no usable logs")
for rs in runs.values(): rs.sort(key=lambda r: r["rep"])

def central3(vals):
    if len(vals) <= 3: return list(vals)
    med = st.median(vals)
    return sorted(vals, key=lambda v: abs(v - med))[:3]
def sd(v): return st.stdev(v) if len(v) > 1 else float("nan")
def rms(v): return math.sqrt(sum(x * x for x in v) / len(v)) if v else float("nan")
def f2(x, w=2, sign=False):
    if x is None or (isinstance(x, float) and math.isnan(x)): return "-"
    return (f"{x:+.{w}f}" if sign else f"{x:.{w}f}").replace("-0.00", "+0.00" if sign else "0.00")

def table(title, head, rows, left=(0,), note=None):
    w = [max(len(str(x)) for x in col) for col in zip(head, *rows)]
    line = lambda r: "  ".join(str(x).ljust(w[i]) if i in left else str(x).rjust(w[i]) for i, x in enumerate(r))
    txt = [title, line(head), "  ".join("-" * x for x in w)] + [line(r) for r in rows] + ([note] if note else [])
    md = [f"### {title}", "", "| " + " | ".join(head) + " |", "|" + "|".join("---" for _ in head) + "|"] + ["| " + " | ".join(map(str, r)) + " |" for r in rows] + ([f"_{note}_"] if note else [])
    return "\n".join(txt), "\n".join(md)
out_txt, out_md = [], []
def emit(t, m): out_txt.append(t); out_md.append(m)

# per arm: level means (all runs / central 3)
arm = {}
for name, rs in runs.items():
    n = min(len(r["err"]) for r in rs)
    cols = [[r["err"][i] for r in rs] for i in range(n)]
    lm_all = [st.mean(c) for c in cols]; lm_c3 = [st.mean(central3(c)) for c in cols]
    per_run = [rmse_bias(r["err"]) for r in rs]
    arm[name] = dict(n=len(rs), levels=n, cols=cols, lm_all=lm_all, lm_c3=lm_c3, per_run=per_run,
                     worst=max(abs(e) for r in rs for e in r["err"]), partial=any(r["partial"] for r in rs))

rows = []
for name, s in arm.items():
    rng = lambda v: f"{min(v):+.1f} .. {max(v):+.1f}"
    rows.append([name + (" *" if s["partial"] else ""), s["n"], f2(rms(s["lm_all"])), f2(st.mean(s["lm_all"]), 2, True), rng(s["lm_all"]),
                 f2(rms(s["lm_c3"])) if s["n"] > 3 else "(same)", rng(s["lm_c3"]) if s["n"] > 3 else "(same)", f"{max(s['lm_all'], key=abs):+.2f}  (level {max(range(len(s['lm_all'])), key=lambda i: abs(s['lm_all'][i]))})"])
emit(*table("1. HEADLINE PER ARM  (errors are LEVEL MEANS; RMSE across levels; bias = mean signed level error)",
            ["ARM", "RUNS", "RMSE % ALL RUNS", "BIAS % ALL", "LEVEL-MEAN ERROR RANGE ALL", "RMSE % CENTRAL 3", "RANGE CENTRAL 3", "WORST LEVEL IN THE MEAN SERIES (|level mean|)"], rows,
            note=("THREE ERROR LABELS used everywhere: (a) LEVEL MEAN = average over repetitions at one level; (b) WORST LEVEL IN THE MEAN SERIES = the largest |level mean| of an arm; (c) WORST SINGLE REPETITION = the largest single-run error at any level (table 2, last column). " if True else "") + ("* includes an unfinished run (completed levels only). " if any(x["partial"] for x in arm.values()) else "") + "With 3 or fewer runs CENTRAL 3 equals ALL RUNS."))

rows = []
for name, s in arm.items():
    pr = s["per_run"]
    rows.append([name, f2(st.mean(p[0] for p in pr)), f2(sd([p[0] for p in pr])), f2(st.mean(p[1] for p in pr), 2, True), f2(sd([p[1] for p in pr])), f"{s['worst']:.1f}"])
emit(*table("2. SPREAD ACROSS REPETITIONS  (each repetition's own RMSE and bias, then averaged)",
            ["ARM", "MEAN OF PER-RUN RMSE %", "SD", "MEAN OF PER-RUN BIAS %", "SD", "WORST SINGLE-RUN |ERR| % (any level)"], rows,
            note="The last column is the largest single-run error at any level. It is NOT a level mean."))

csv_rows = []
for name, rs in runs.items():
    s = arm[name]; rows = []
    for i in range(s["levels"]):
        g = [r["gt"][i] for r in rs]; p = [r["pred"][i] for r in rs]; e = s["cols"][i]; lv = rs[0]["lv"][i]
        rows.append([i, lv["p"] if lv["p"] is not None else "-", f"{lv['pct']:.0f}" if lv["pct"] is not None else "-", f"{st.mean(g):.0f}", f"{st.mean(p):.0f}",
                     f2(s["lm_all"][i], 2, True), f2(s["lm_c3"][i], 2, True) if s["n"] > 3 else "(same)", f"{min(e):+.1f} .. {max(e):+.1f}"])
        csv_rows.append([name, i, lv["p"], lv["pct"], st.mean(g), st.mean(p), s["lm_all"][i], s["lm_c3"][i], min(e), max(e), len(rs)])
    emit(*table(f"3. PER-LEVEL RESULTS - {name}  ({len(rs)} run(s))", ["LEVEL", "TARGET us", "OPT %", "TRUTH req/s (mean)", "PREDICTED req/s (mean)",
                "ERROR % LEVEL MEAN ALL", "ERROR % LEVEL MEAN CENTRAL 3", "SINGLE-RUN RANGE"], rows))

# paired comparison freeze (Slowpoke) vs hold (NetPoke)
pairs = [(k[:-len("_freeze")], k, k[:-len("_freeze")] + "_hold") for k in runs if k.endswith("_freeze") and k[:-len("_freeze")] + "_hold" in runs]
for pre, kf, kh in pairs:
    F = {r["rep"]: r for r in runs[kf]}; H = {r["rep"]: r for r in runs[kh]}
    reps = sorted(set(F) & set(H)); n = len(reps)
    if n == 0: continue
    L = min(arm[kf]["levels"], arm[kh]["levels"]); rows = []
    def ci(d):
        m = st.mean(d)
        if len(d) < 2: return m, float("nan"), float("nan")
        h = tcrit(len(d) - 1) * sd(d) / math.sqrt(len(d)); return m, m - h, m + h
    for i in range(L):
        d = [abs(F[k]["err"][i]) - abs(H[k]["err"][i]) for k in reps]; m, lo, hi = ci(d)
        lv = F[reps[0]]["lv"][i]
        db = [F[k]["err"][i] - H[k]["err"][i] for k in reps]; mb, lob, hib = ci(db)
        rows.append([i, lv["p"] if lv["p"] is not None else "-", f2(st.mean(F[k]["err"][i] for k in reps), 2, True), f2(st.mean(H[k]["err"][i] for k in reps), 2, True),
                     f2(m, 2, True), f"{f2(lo, 2, True)} .. {f2(hi, 2, True)}", f"{sum(1 for x in d if x > 0)}/{n}",
                     f2(mb, 2, True), f"{f2(lob, 2, True)} .. {f2(hib, 2, True)}"])
    d = [rmse_bias(F[k]["err"][:L])[0] - rmse_bias(H[k]["err"][:L])[0] for k in reps]; m, lo, hi = ci(d)
    db = [rmse_bias(F[k]["err"][:L])[1] - rmse_bias(H[k]["err"][:L])[1] for k in reps]; mb, lob, hib = ci(db)
    rows.append(["ALL", "-", "-", "-", f2(m, 2, True), f"{f2(lo, 2, True)} .. {f2(hi, 2, True)}", f"{sum(1 for x in d if x > 0)}/{n}",
                 f2(mb, 2, True), f"{f2(lob, 2, True)} .. {f2(hib, 2, True)}"])
    emit(*table(f"4. PAIRED COMPARISON - {pre}: _freeze (Slowpoke) vs _hold (NetPoke), {n} paired repetition(s)",
                ["LEVEL", "TARGET us", "MEAN ERR % FREEZE", "MEAN ERR % HOLD", "MEAN d = |err freeze| - |err hold|  (+ = hold smaller)", "95% INTERVAL FOR d", "REPS WHERE HOLD SMALLER", "MEAN d_bias = err freeze - err hold (signed)", "95% INTERVAL FOR d_bias"], rows,
                note="Last row 'ALL' is the same comparison on each repetition's RMSE and signed bias (freeze minus hold). The signed columns show direction (does the hold move predictions up or down), the absolute columns show size. Intervals are wide when n is small."))

if a.q1_eff:
    rows = []; scale = 2.0 / a.q1_eff     # main.py's delay term is d*c1/q1 with q1 = 2; with q1_eff it scales by 2/q1_eff
    for name, rs in runs.items():
        en, ee = [], []
        for r in rs:
            e_alt = []
            for g, sl_, p in zip(r["gt"], r["slow"], r["pred"]):
                delta = 1.0 / sl_ - 1.0 / p if sl_ > 0 and p > 0 else float("nan")
                den = 1.0 / sl_ - delta * scale if not math.isnan(delta) else float("nan")
                e_alt.append(100 * ((1.0 / den) - g) / g if den == den and den > 0 else float("nan"))
            en.append(rmse_bias(r["err"])); ee.append(rmse_bias(e_alt))
        rows.append([name, f2(st.mean(x[0] for x in en)), f2(st.mean(x[1] for x in en), 2, True), f2(st.mean(x[0] for x in ee)), f2(st.mean(x[1] for x in ee), 2, True)])
    emit(*table(f"6. NOMINAL q1 = 2 vs MEASURED q1_eff = {a.q1_eff:g}  (Eq. 9 re-evaluated; per-run RMSE and bias averaged over repetitions)",
                ["ARM", "RMSE % q1=2 (as run)", "BIAS % q1=2", f"RMSE % q1_eff={a.q1_eff:g}", f"BIAS % q1_eff={a.q1_eff:g}"], rows,
                note="Only the delay term of Eq. 9 is rescaled (delta x 2 / q1_eff); nothing is re-measured. The q1=2 columns are the as-run numbers and are the primary result; q1_eff is reported beside them."))

rows = []
for name, rs in runs.items():
    for r in rs:
        e = rmse_bias(r["err"]); rows.append([name, r["rep"], f2(e[0]), f2(e[1], 2, True), f"{max(abs(x) for x in r['err']):.1f}", f"{r['base']:.0f}" if r["base"] else "-", "unfinished" if r["partial"] else "finished"])
emit(*table("5. EVERY REPETITION  (nothing hidden)", ["ARM", "REP", "RMSE %", "BIAS %", "WORST |ERR| % (single run)", "BASELINE req/s", "STATE"], rows))

print("\n\n".join(out_txt))
os.makedirs(a.out, exist_ok=True)
open(os.path.join(a.out, "summary.md"), "w").write("# Results summary\n\n" + "\n\n".join(out_md) + "\n")
with open(os.path.join(a.out, "levels.csv"), "w", newline="") as f:
    w = csv.writer(f); w.writerow(["arm", "level", "target_us", "optimisation_pct", "truth_req_s_mean", "predicted_req_s_mean", "error_pct_level_mean_all", "error_pct_level_mean_central3", "error_pct_single_run_min", "error_pct_single_run_max", "runs"]); w.writerows(csv_rows)
made = []
try:
    import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
    for name, rs in runs.items():
        n = arm[name]["levels"]; x = [rs[0]["lv"][i]["p"] if rs[0]["lv"][i]["p"] is not None else i for i in range(n)]
        fig, ax = plt.subplots(2, 1, figsize=(7, 6), sharex=True)
        ax[0].plot(x, [st.mean(r["gt"][i] for r in rs) for i in range(n)], "o-", label="truth (really optimised)")
        ax[0].plot(x, [st.mean(r["pred"][i] for r in rs) for i in range(n)], "s--", label="predicted"); ax[0].set_ylabel("throughput (req/s)"); ax[0].legend(); ax[0].set_title(name)
        ax[1].bar(range(n), arm[name]["lm_all"]); ax[1].axhline(0, color="k", lw=.8)
        for i in range(n): ax[1].plot([i, i], [min(arm[name]["cols"][i]), max(arm[name]["cols"][i])], "k_-", lw=1)
        ax[1].set_ylabel("error %  (+ = over-predicts); bar = level mean, line = single-run range"); ax[1].set_xlabel("target processing time (us); left = biggest optimisation"); ax[1].set_xticks(range(n)); ax[1].set_xticklabels(x, rotation=45)
        fig.tight_layout(); fp = os.path.join(a.out, f"chart_{name}.png"); fig.savefig(fp, dpi=130); plt.close(fig); made.append(fp)
except Exception as e:
    print(f"(charts skipped: {e})")
print(f"\nSaved: {os.path.join(a.out,'summary.md')}, {os.path.join(a.out,'levels.csv')}" + "".join(f", {os.path.basename(m)}" for m in made) + f"   (folder {a.out})")
