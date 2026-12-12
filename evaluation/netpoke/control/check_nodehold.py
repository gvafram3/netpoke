#!/usr/bin/env python3
"""Point-B validity check for ONE holdAB run (Amendment 3, P1 decision 2).

  check_nodehold.py --helper-log noded.log --poker-log service2.log [--from UPTIME_S --to UPTIME_S] [--tol N]

A run is VALID only if, inside the run's time window (CLOCK_MONOTONIC seconds, the uptime_s both logs print):
  - the helper's hold count equals Poker's pause count within --tol (default 0; the cluster tolerance is declared before P3),
  - the helper log has no FAIL, auto-release or disconnect-release line,
  - the Poker log has no 'nodehold: FAILED' line.
Prints the counts and VALID or INVALID with every reason; exit code 0 = VALID, 1 = INVALID, 2 = unusable input.
Without --from/--to the whole of both logs is used (unit tests); on the cluster pass the run's window, because one helper
serves many runs. Poker's pause_start marker is printed with 1 ms resolution."""
import argparse, re, sys

ap = argparse.ArgumentParser()
ap.add_argument("--helper-log", required=True); ap.add_argument("--poker-log", required=True)
ap.add_argument("--from", dest="t0", type=float, default=None); ap.add_argument("--to", dest="t1", type=float, default=None)
ap.add_argument("--tol", type=int, default=0)
a = ap.parse_args()
UP = re.compile(r"uptime_s=([0-9.]+)")
inwin = lambda t: (a.t0 is None or t >= a.t0) and (a.t1 is None or t <= a.t1)

def lines(path):
    try: return open(path, errors="replace").read().splitlines()
    except OSError as e: print(f"UNUSABLE cannot read {path}: {e}"); sys.exit(2)

c = {"helper_holds": 0, "helper_releases": 0, "helper_fail": 0, "helper_auto": 0, "helper_disc": 0,
     "poker_pauses": 0, "poker_nodeholds": 0, "poker_failed": 0}
for l in lines(a.helper_log):
    m = UP.search(l)
    if not l.startswith("noded:") or not m or not inwin(float(m.group(1))): continue
    if " hold client=" in l and " dup " not in l: c["helper_holds"] += 1
    elif " release client=" in l and "WITHOUT" not in l: c["helper_releases"] += 1
    if " FAIL " in l or "WITHOUT hold" in l: c["helper_fail"] += 1
    if " auto-release " in l: c["helper_auto"] += 1
    if " disconnect-release " in l: c["helper_disc"] += 1
for l in lines(a.poker_log):
    m = UP.search(l)
    t = float(m.group(1)) if m else None
    if "nodehold: FAILED" in l and (t is None or inwin(t)): c["poker_failed"] += 1   # a FAILED line without a time still counts
    if t is None or not inwin(t): continue
    if "poker: pause_start" in l: c["poker_pauses"] += 1
    elif "nodehold: hold n=" in l: c["poker_nodeholds"] += 1

why = []
if c["poker_pauses"] == 0: why.append("no Poker pauses in the window (wrong log or window?)")
if abs(c["helper_holds"] - c["poker_pauses"]) > a.tol: why.append(f"helper holds {c['helper_holds']} vs Poker pauses {c['poker_pauses']} (tol {a.tol})")
for k, txt in (("helper_fail", "helper FAIL lines"), ("helper_auto", "helper auto-release lines"),
               ("helper_disc", "helper disconnect-release lines"), ("poker_failed", "Poker 'nodehold: FAILED' lines")):
    if c[k]: why.append(f"{c[k]} {txt}")
print("counts: " + " ".join(f"{k}={v}" for k, v in c.items()))
print("VALID" if not why else "INVALID: " + "; ".join(why))
sys.exit(0 if not why else 1)
