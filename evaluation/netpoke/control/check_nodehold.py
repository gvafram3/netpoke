#!/usr/bin/env python3
"""Point-B validity check for ONE holdAB run (Amendment 3, P1 decision 2; strictness approved by the user 2026-12-12 ~17:40 UTC).

  check_nodehold.py --helper-log noded.log --poker-log service2.log [--from UPTIME_S --to UPTIME_S] [--tol N]

VALIDITY RULES (any failure = INVALID, exit 1), counted inside the window (CLOCK_MONOTONIC seconds, the uptime_s both logs print):
  - the helper's hold count equals Poker's pause count: exactly (tol 0) over a whole pod life (no --from/--to), and at most 2
    apart inside a measurement window (--from/--to given; one cut pause possible at each edge). --tol overrides both;
  - the helper log has no FAIL, auto-release or disconnect-release line;
  - the Poker log has no 'nodehold: FAILED' line.
REPORTS (printed, flagged, never change VALID/INVALID):
  - time to close B as Poker sees it ('nodehold: hold took_ns', request -> answer): p50, p99, max; FLAG if p99 > 1 ms;
  - each hold's duration against its pause's duration, FLAG for every pause where they differ by more than 1 ms:
      hold  = how long B was closed as the helper logs it (helper 'B open ... closed_ms': from the end of the close call to the
              END of the open call; opening a full plug sends the backlog inside that call, 0.2-0.7 ms in the P1 unit test);
      pause = Poker's hold answer -> Poker's release request ('nodehold: hold/release uptime_s', microsecond resolution;
              this span contains SIGSTOP ... SIGCONT and nothing else but two printf calls and the recover-FIFO write).
    Poker's pause_start/pause_end markers are printed to 1 ms only (poker.c, unchanged), so a 1 ms flag on them would mostly
    measure rounding; their difference is printed for information only.
    Pairing is by time: each Poker hold is paired with the latest helper 'B closed' at or before its answer that is not yet used.
Exit code 0 = VALID, 1 = INVALID, 2 = unusable input."""
import argparse, re, sys

ap = argparse.ArgumentParser()
ap.add_argument("--helper-log", required=True); ap.add_argument("--poker-log", required=True)
ap.add_argument("--from", dest="t0", type=float, default=None); ap.add_argument("--to", dest="t1", type=float, default=None)
ap.add_argument("--tol", type=int, default=None, help="override: default 0 over a whole pod life, 2 with --from/--to")
ap.add_argument("--flag-ms", type=float, default=1.0, help="report threshold for close-time p99 and hold-vs-pause (default 1 ms)")
ap.add_argument("--list-flags", type=int, default=10, help="print at most this many flagged pauses (default 10)")
a = ap.parse_args()
windowed = a.t0 is not None or a.t1 is not None
tol = a.tol if a.tol is not None else (2 if windowed else 0)
UP = re.compile(r"uptime_s=([0-9.]+)")
NUM = lambda key, l: (lambda m: float(m.group(1)) if m else None)(re.search(key + r"=([0-9.]+)", l))
inwin = lambda t: (a.t0 is None or t >= a.t0) and (a.t1 is None or t <= a.t1)

def lines(path):
    try: return open(path, errors="replace").read().splitlines()
    except OSError as e: print(f"UNUSABLE cannot read {path}: {e}"); sys.exit(2)

c = {"helper_holds": 0, "helper_releases": 0, "helper_fail": 0, "helper_auto": 0, "helper_disc": 0,
     "poker_pauses": 0, "poker_nodeholds": 0, "poker_failed": 0}
b_closed, b_spans = [], {}            # helper: times B closed; closed time -> closed_ms of the matching 'B open'
last_closed = None
for l in lines(a.helper_log):
    m = UP.search(l)
    if not l.startswith("noded:") or not m: continue
    t = float(m.group(1))
    if " B closed " in l: last_closed = t; b_closed.append(t)
    elif " B open " in l and last_closed is not None:
        b_spans[last_closed] = NUM("closed_ms", l); last_closed = None
    if not inwin(t): continue
    if " hold client=" in l and " dup " not in l: c["helper_holds"] += 1
    elif " release client=" in l and "WITHOUT" not in l: c["helper_releases"] += 1
    if " FAIL " in l or "WITHOUT hold" in l: c["helper_fail"] += 1
    if " auto-release " in l: c["helper_auto"] += 1
    if " disconnect-release " in l: c["helper_disc"] += 1

holds, pauses = [], []                # Poker: (answer time, took_ms, release request time); (pause_start, pause_end)
cur = None; ps = None
for l in lines(a.poker_log):
    m = UP.search(l)
    t = float(m.group(1)) if m else None
    if "nodehold: FAILED" in l and (t is None or inwin(t)): c["poker_failed"] += 1   # a FAILED line without a time still counts
    if t is None: continue
    if "nodehold: hold n=" in l: cur = [t, NUM("took_ns", l) / 1e6, None]
    elif "nodehold: release took_ns" in l and cur is not None: cur[2] = t; holds.append(cur); cur = None
    elif "poker: pause_start" in l: ps = t
    elif "poker: pause_end" in l and ps is not None: pauses.append((ps, t)); ps = None
    if not inwin(t): continue
    if "poker: pause_start" in l: c["poker_pauses"] += 1
    elif "nodehold: hold n=" in l: c["poker_nodeholds"] += 1

why = []
if c["poker_pauses"] == 0: why.append("no Poker pauses in the window (wrong log or window?)")
if abs(c["helper_holds"] - c["poker_pauses"]) > tol: why.append(f"helper holds {c['helper_holds']} vs Poker pauses {c['poker_pauses']} (tol {tol})")
for k, txt in (("helper_fail", "helper FAIL lines"), ("helper_auto", "helper auto-release lines"),
               ("helper_disc", "helper disconnect-release lines"), ("poker_failed", "Poker 'nodehold: FAILED' lines")):
    if c[k]: why.append(f"{c[k]} {txt}")
print("counts: " + " ".join(f"{k}={v}" for k, v in c.items()) + f"  (count tolerance {tol}{', window' if windowed else ', whole log'})")

def pct(v, q):
    s = sorted(v); return s[min(len(s) - 1, int(round(q / 100 * (len(s) - 1))))] if s else float("nan")

# Report 1: time to close B (Poker's request -> answer)
took = [h[1] for h in holds if inwin(h[0])]
if took:
    p99 = pct(took, 99)
    print(f"report close_time_ms: n={len(took)} p50={pct(took, 50):.3f} p99={p99:.3f} max={max(took):.3f}"
          + (f"  FLAG p99 > {a.flag_ms:g} ms" if p99 > a.flag_ms else "  ok"))
else: print("report close_time_ms: no Poker hold lines in the window")

# Report 2: each hold's duration against its pause's duration
used, rows, unpaired = set(), [], 0
if cur is not None and inwin(cur[0]): unpaired += 1     # a hold whose release Poker never sent (killed, cut log)
bc = sorted(b_closed)
for ans, _, rel in holds:
    if not inwin(ans): continue
    cand = [t for t in bc if t <= ans + 1e-6 and t not in used and ans - t < 2.0]
    if not cand or b_spans.get(cand[-1]) is None: unpaired += 1; continue
    tb = cand[-1]; used.add(tb)
    hold_ms, pause_ms = b_spans[tb], (rel - ans) * 1e3
    rows.append((ans, hold_ms, pause_ms, hold_ms - pause_ms))
flag = [r for r in rows if abs(r[3]) > a.flag_ms]
if rows:
    d = [r[3] for r in rows]
    print(f"report hold_vs_pause_ms: paired={len(rows)} unpaired={unpaired} diff(hold-pause) p50={pct(d, 50):+.3f} "
          f"min={min(d):+.3f} max={max(d):+.3f}  flagged(|diff|>{a.flag_ms:g} ms)={len(flag)}" + ("  FLAG" if flag or unpaired else "  ok"))
    for r in flag[:a.list_flags]:
        print(f"  FLAG pause at uptime_s={r[0]:.6f}: hold {r[1]:.3f} ms vs pause {r[2]:.3f} ms (diff {r[3]:+.3f})")
else: print(f"report hold_vs_pause_ms: nothing paired (unpaired={unpaired})")
mk = [(e - s) * 1e3 for s, e in pauses if inwin(s)]
if mk and rows:
    print(f"info marker pause_end-pause_start (1 ms resolution, not flagged): n={len(mk)} mean={sum(mk) / len(mk):.3f} ms; "
          f"mean paired hold={sum(r[1] for r in rows) / len(rows):.3f} ms")

print("VALID" if not why else "INVALID: " + "; ".join(why))
sys.exit(0 if not why else 1)
