#!/usr/bin/env python3
"""P3 item: total extra point-B hold time per holdAB step, as a percentage of total pause time. Read-only.
  extra_hold.py --arm-start ISO [--known DIR ...] HELPER_LOG PODLOG_DIR [LEAK_PODLOG]
Definitions = check_nodehold.py's: pause = Poker's release request - Poker's hold answer (us clock); hold = the helper's 'B closed'
span (closed_ms); close = Poker's hold request -> answer (took_ns). extra = close + (hold - pause). Per pod life (= one step; order:
baseline, GT/slowdown alternating, then the capture session). Pod lives are attributed as in p3_check.py (control/p3_podlives.py:
created after --arm-start; a foreign life is excluded only if byte-identical to an earlier saved arm-end / capture log); the attribution
lines are printed first, and a NOT OK attribution makes the exit code 1 (report-only tool: the driver ignores it)."""
import re, sys, os, glob
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "control")); import p3_podlives
arm_start, known, argv = p3_podlives.parse(sys.argv[1:])
helper, pdir = argv[0], argv[1]; extra_logs = argv[2:]
UP = re.compile(r"uptime_s=([0-9.]+)"); NUM = lambda k, l: float(re.search(k + r"=([0-9.]+)", l).group(1))
bc = []                                       # (closed time, closed_ms)
last = None
for l in open(helper, errors="replace"):
    if not l.startswith("noded:"): continue
    t = float(UP.search(l).group(1))
    if " B closed " in l: last = t
    elif " B open " in l and last is not None: bc.append((last, NUM("closed_ms", l))); last = None
files, att, att_ok = p3_podlives.attribute(sorted(glob.glob(os.path.join(pdir, "*.log"))) + extra_logs, arm_start, known)
for l in att: print(l)
steps = ["baseline"] + [f"{k} {L}" for L in ("400", "560", "760") for k in ("GT", "slowdown")]
used = set(); TOT = {}
print(f"{'step':>13} {'pod':>28} {'n':>5} {'sum pause ms':>13} {'sum close ms':>12} {'sum hold-pause ms':>17} {'extra % of pause':>16}")
for i, f in enumerate(files):
    name = "capture 400" if f in extra_logs else (steps[i] if i < len(steps) else f"extra{i}")
    holds = []; cur = None
    for l in open(f, errors="replace"):
        m = UP.search(l)
        if "nodehold: hold n=" in l: cur = [float(m.group(1)), NUM("took_ns", l) / 1e6]
        elif "nodehold: release took_ns" in l and cur: holds.append((cur[0], cur[1], float(m.group(1)))); cur = None
    sp = sc = sd = 0.0; n = 0
    for ans, close, rel in holds:
        cand = [k for k, (t, _) in enumerate(bc) if t <= ans + 1e-6 and ans - t < 2.0 and k not in used]
        if not cand: continue
        k = cand[-1]; used.add(k); pause = (rel - ans) * 1e3; hold = bc[k][1]
        sp += pause; sc += close; sd += hold - pause; n += 1
    pod = re.sub(r"^.*_(service2-[a-z0-9-]+)\.log$", r"\1", os.path.basename(f))
    pct = 100 * (sc + sd) / sp if sp > 0 else float("nan")
    print(f"{name:>13} {pod:>28} {n:5d} {sp:13.1f} {sc:12.1f} {sd:17.1f} {pct:15.2f}%")
sys.exit(0 if att_ok else 1)
