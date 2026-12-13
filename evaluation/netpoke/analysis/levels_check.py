#!/usr/bin/env python3
"""READ-ONLY analysis tool (Amendment 3, 400 us investigation, 2026-12-13): did every step deploy what its level requires?
  levels_check.py RUN_LOG PODLOG_DIR [RUN_LOG PODLOG_DIR ...]
Expected (main.py, mutex, target service1, base 800 us, request ratio 1/1, cpu quota 2/2): baseline SPIN_TIME_SERVICE1=800, delays 0;
ground truth at p: SPIN_TIME_SERVICE1=p, delays 0; slowdown at p: SPIN_TIME_SERVICE1=800, SLOWPOKE_DELAY_MICROS_SERVICE2=(800-p)/2,
SLOWPOKE_DELAY_MICROS_SERVICE1=0. Reads each call's configuration line in the run log and service2's deployed SLOWPOKE_DELAY_MICROS
from its pod logs (pod-life order; the previous arm's terminating pod excluded as in p3_check.py). Exit 0 if all match. Writes nothing."""
import sys
import re, os, glob
# expected (main.py, mutex: target service1, base 800 us, request_ratio 1/1, cpu_quota 2/2):
#   baseline: SPIN_TIME_SERVICE1=800, delays 0 | GT at p: SPIN_TIME_SERVICE1=p, delays 0
#   slowdown at p: SPIN_TIME_SERVICE1=800, SLOWPOKE_DELAY_MICROS_SERVICE2=(800-p)/2 (service delay (800-p) / its cpu_quota 2),
#   SLOWPOKE_DELAY_MICROS_SERVICE1=0 (target)
def expect(step, p):
    if step == "baseline": return (800, 0.0, 0.0)
    if step == "truth": return (p, 0.0, 0.0)
    return (800, 0.0, (800 - p) / 2)
def check(runlog, podlogdir):
    print(f"=== {os.path.basename(runlog)}")
    t = open(runlog, errors="replace").read().splitlines()
    rng = next((l for l in t if "Actual processing time range" in l), "")
    print("   " + rng.strip())
    levels = [int(x) for x in re.findall(r"\d+", rng.split(":", 1)[1])] if rng else []
    cur, lvl_i, ok = None, -1, True
    rows = []
    for l in t:
        if "Running baseline experiment" in l: cur = "baseline"
        m = re.search(r"Running (\d+)th groundtruth", l)
        if m: cur = "truth"; lvl_i = int(m.group(1))
        m = re.search(r"Running (\d+)th slowdown", l)
        if m: cur = "slowdown"; lvl_i = int(m.group(1))
        if "[exp] Running" in l and "configuration:" in l:
            spin = float(re.search(r"'SPIN_TIME_SERVICE1': '([0-9.]+)'", l).group(1))
            d1 = float(re.search(r"'SLOWPOKE_DELAY_MICROS_SERVICE1': '([0-9.]+)'", l).group(1))
            d2 = float(re.search(r"'SLOWPOKE_DELAY_MICROS_SERVICE2': '([0-9.]+)'", l).group(1))
            p = levels[lvl_i] if cur != "baseline" else None
            e = expect(cur, p); good = (spin, d1, d2) == e; ok &= good
            rows.append((cur, p, spin, d1, d2, e, good))
    for cur, p, spin, d1, d2, e, good in rows:
        print(f"   {cur:9s} level {str(p):>4}: SPIN_TIME_SERVICE1={spin:g} DELAY_S1={d1:g} DELAY_S2={d2:g}   expected {e[0]:g}/{e[1]:g}/{e[2]:g}  {'OK' if good else 'MISMATCH'}")
    # deployed in service2's pods (its own env print), in pod-life order, previous arm's stray excluded by name
    NAME = re.compile(r"^\d{8}T\d{6}Z_(.+?)_(service2-[a-z0-9-]+)\.log$")
    other = set()
    for g in glob.glob(os.path.join(os.path.dirname(podlogdir.rstrip("/")), "*", "*arm-end*.log")):
        if os.path.dirname(g) != podlogdir.rstrip("/"):
            m = NAME.match(os.path.basename(g)); other.add(m.group(2)) if m else None
    lives = [f for f in sorted(glob.glob(podlogdir + "/*.log")) if not (NAME.match(os.path.basename(f)) and NAME.match(os.path.basename(f)).group(2) in other)]
    dep = []
    for f in lives:
        L = open(f, errors="replace").read()
        dm = re.search(r"SLOWPOKE_DELAY_MICROS=(-?[0-9.]+)", L)
        dep.append(float(dm.group(1)) if dm else None)
    want = [r[4] for r in rows]
    print(f"   service2 pod logs (deployed SLOWPOKE_DELAY_MICROS, pod-life order): {dep}")
    print(f"   run-log DELAY_S2 per call (same order):                         {want}  -> {'MATCH' if dep == want else 'DIFFER'}")
    ok &= dep == want
    print(f"   ALL STEPS {'OK' if ok else 'NOT OK'}")
    return ok
allok = True
args = sys.argv[1:]
if not args or len(args) % 2: sys.exit("usage: levels_check.py RUN_LOG PODLOG_DIR [RUN_LOG PODLOG_DIR ...]")
for k in range(0, len(args), 2): allok &= check(args[k], args[k + 1])
sys.exit(0 if allok else 1)
