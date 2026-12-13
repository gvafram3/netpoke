#!/usr/bin/env python3
"""READ-ONLY analysis tool (Amendment 3, 400 us investigation, 2026-12-13): main.py's RAW throughputs/errors vs the counter-corrected ones.
  corrected_errors.py [--kit DIR] [--level0 GLOB] RUN_LOG...
For each RUN_LOG: raw baseline / ground truth / slowdown / error % (main.py's final lines) and the same after slowlog.py's correction
(run.sh's fix_req_num caps the per-thread request counter; main.py still divides NUM_REQ by the mean stop time; the correction
multiplies each throughput by capped/planned and recomputes the prediction with main.py's own delta). --level0 GLOB (repeatable): also a table of
level-0 (first level) raw vs corrected errors over the matching <arm>_rep<N>.log files (e.g. the Amendment 2 logs). Writes nothing.
Amendment 2 = --level0 '~/results/cpu_*_rep[1-5].log' --level0 '~/results/net_*_rep[1-5].log' --level0 '~/results/n2_*_rep[1-5].log'
(never a bare *_rep*.log: it also matches pilot/timing logs). --kit: folder holding slowlog.py (default ~/kit/control, else this repo's control/)."""
import sys, glob, re, os, statistics as st, argparse
ap = argparse.ArgumentParser(); ap.add_argument("logs", nargs="*"); ap.add_argument("--kit", default=None); ap.add_argument("--level0", action="append", default=[])
a = ap.parse_args()
kit = a.kit or (os.path.expanduser("~/kit/control") if os.path.exists(os.path.expanduser("~/kit/control/slowlog.py")) else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "control"))
sys.path.insert(0, kit)
from slowlog import parse_log
def raw(p):
    t = open(p, errors="replace").read()
    g = lambda k: [float(x) for x in re.search(r"\[test.py\] " + k + r":\s+\[([^\]]*)\]", t).group(1).split(",")]
    b = float(re.search(r"\[test.py\] Baseline throughput:\s+([0-9.]+)", t).group(1))
    return b, g("Groundtruth"), g("Slowdown"), g("Predicted"), g("Error percentage")
def show(p):
    b, G, S, P, E = raw(p); d = parse_log(p); f = d["final"]
    print(f"{os.path.basename(p)}: capped measurements {d.get('capped')}")
    print(f"   RAW       baseline {b:7.1f} | GT {[round(x, 1) for x in G]} | slowdown {[round(x, 1) for x in S]} | error % {[round(x, 2) for x in E]}")
    print(f"   CORRECTED baseline {d['baseline']:7.1f} | GT {[round(x, 1) for x in f['Groundtruth']]} | slowdown {[round(x, 1) for x in f['Slowdown']]} | error % {[round(x, 2) for x in f['Error percentage']]}")
for p in a.logs: show(p)
if a.level0:
    print("\nLEVEL 0 (first level): raw main.py error vs counter-corrected, files matching", " ".join(a.level0))
    rows = []
    for p in sorted(set(f for g in a.level0 for f in glob.glob(os.path.expanduser(g)))):
        if not re.match(r"[a-z0-9_]+_rep\d+\.log$", os.path.basename(p)): continue
        try: b, G, S, P, E = raw(p); d = parse_log(p)
        except Exception as e: print("  skip", os.path.basename(p), e); continue
        rows.append((os.path.basename(p), E[0], d["final"]["Error percentage"][0], d.get("capped"), d["range"][0] if d.get("range") else None))
    for r in rows: print(f"   {r[0]:32s} level0={r[4]} raw {r[1]:8.2f}%   corrected {r[2]:7.2f}%   capped steps {r[3]}")
    if rows: print(f"   n={len(rows)}  raw: mean {st.mean(r[1] for r in rows):.2f}%, max {max(r[1] for r in rows):.2f}% | corrected: mean {st.mean(r[2] for r in rows):.2f}%, max |err| {max(abs(r[2]) for r in rows):.2f}%")
