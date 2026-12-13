#!/usr/bin/env python3
"""Amendment 3, open item 1 fix A: PER-STEP CHECK that baseline and ground-truth steps ran with NO holds and slowdown steps with the arm's.

  p3_stepcheck.py ARM_KIND RUN_LOG PODLOG_DIR [EXTRA_POD_LOG ...]       ARM_KIND = freeze | holdA | holdAB

(1) Run log (main.py with SLOWPOKE_NOHOLD_SUBDIR; covers BOTH services, since a step's deploy folder holds both yamls): every
    '[exp] step=' call is read with the '[run.sh] deploying from ...' line that follows it. baseline / truth calls must deploy from
    .../yamls/nohold (override line present); slowdown calls must have NO override line (the arm's yamls). At least 1 baseline, and as
    many truth calls as slowdown calls before reruns (>= 1 each). A log without any '[exp] step=' line fails (fix A was not active).
(2) service2 pod logs (one file = one pod life; the previous arm's terminating pod is excluded exactly as in p3_check.py). Role of a pod
    life = slowdown if its SLOWPOKE_DELAY_MICROS > 0, else baseline/truth (the levels are < 800 us, so every slowdown has a delay > 0).
    baseline/truth lives: Poker pause markers > 0 (pauses kept), 0 'netpoke:' lines (point A off) and 0 'nodehold:' lines (point B off).
    slowdown lives: freeze -> 0 'netpoke:' and 0 'nodehold:' lines; holdA -> 'netpoke: hold' lines = pauses, 0 'nodehold:' lines;
    holdAB -> 'netpoke: hold' lines = pauses and 'nodehold: hold' lines = pauses, 0 'nodehold: FAILED' lines.
    A life without 'FIFO created' before its first pause, or without a SLOWPOKE_DELAY_MICROS line, is NOT VERIFIABLE (fails).
Exit 0 only if every call and every pod life passes, with at least one life of each role."""
import glob, os, re, sys

kind, runlog, pdir, extra = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
if kind not in ("freeze", "holdA", "holdAB"): sys.exit(f"ARM_KIND must be freeze|holdA|holdAB, not {kind}")
ok = True
# ---- (1) run log
calls = []
for l in open(runlog, errors="replace"):
    m = re.search(r"\[exp\] step=(\w+) yamls=", l)
    if m: calls.append([m.group(1), []]); continue
    m = re.search(r"\[run\.sh\] deploying from (\S+) \(SLOWPOKE_YAML_SUBDIR override\)", l)
    if m and calls: calls[-1][1].append(m.group(1))
cnt = {k: sum(c[0] == k for c in calls) for k in ("baseline", "truth", "slowdown")}
bad = []
for i, (step, dep) in enumerate(calls):
    want_nohold = step in ("baseline", "truth")
    good = (len(dep) == 1 and dep[0].rstrip("/").endswith("/yamls/nohold")) if want_nohold else not dep
    if not good: bad.append(f"call {i + 1} step={step} override lines={dep or 'none'}")
r1 = bool(calls) and not bad and cnt["baseline"] >= 1 and cnt["truth"] >= 1 and cnt["slowdown"] >= 1
print(f"RUN LOG: {len(calls)} calls (baseline {cnt['baseline']}, truth {cnt['truth']}, slowdown {cnt['slowdown']}); "
      f"wrong deploy folder: {len(bad)} -> {'OK' if r1 else 'NOT OK'}")
for b in bad: print(f"   {b}")
if not calls: print("   no '[exp] step=' line: fix A was not active in this run")
ok &= r1
# ---- (2) pod logs
NAME = re.compile(r"^\d{8}T\d{6}Z_(.+?)_(service2-[a-z0-9-]+)\.log$")
files = sorted(glob.glob(os.path.join(pdir, "*.log"))) + extra
other_armend = set()
for d in glob.glob(os.path.join(os.path.dirname(os.path.abspath(pdir.rstrip("/"))), "*")):
    if os.path.abspath(d) == os.path.abspath(pdir.rstrip("/")) or not os.path.isdir(d): continue
    for g in glob.glob(os.path.join(d, "*.log")):
        m = NAME.match(os.path.basename(g))
        if m and m.group(1) == "arm-end": other_armend.add(m.group(2))
roles = {"nohold": 0, "slowdown": 0}
for f in files:
    name = os.path.basename(f); m = NAME.match(name)
    if f not in extra and m and m.group(2) in other_armend:
        print(f"{name}: EXCLUDED (previous arm's pod: also saved as another arm's arm-end log)"); continue
    L = open(f, errors="replace").read().splitlines()
    fp = next((i for i, l in enumerate(L) if l.startswith("poker: pause_start")), len(L))
    dm = next((re.search(r"SLOWPOKE_DELAY_MICROS=(-?[0-9.]+)", l) for l in L if l.startswith("SLOWPOKE_DELAY_MICROS=")), None)
    if "FIFO created" not in L[:fp] or not dm:
        print(f"{name}: NOT VERIFIABLE ({'start lost' if 'FIFO created' not in L[:fp] else 'no SLOWPOKE_DELAY_MICROS line'})"); ok = False; continue
    delay = float(dm.group(1)); role = "slowdown" if delay > 0 else "nohold"; roles[role] += 1
    P = sum(l.startswith("poker: pause_start") for l in L); A = sum(l.startswith("netpoke:") for l in L)
    Ah = sum(l.startswith("netpoke: hold") for l in L); B = sum(l.startswith("nodehold:") for l in L)
    Bh = sum(l.startswith("nodehold: hold") for l in L); Bf = sum(l.startswith("nodehold: FAILED") for l in L)
    if role == "nohold":   want = P > 0 and A == 0 and B == 0
    elif kind == "freeze": want = A == 0 and B == 0
    elif kind == "holdA":  want = P > 0 and Ah == P and B == 0
    else:                  want = P > 0 and Ah == P and Bh == P and Bf == 0
    print(f"{name}: {'baseline/truth' if role == 'nohold' else 'slowdown'} (delay {delay:g}) pauses={P} A_lines={A} A_holds={Ah} "
          f"B_lines={B} B_holds={Bh} B_failed={Bf} -> {'OK' if want else 'NOT OK'}")
    ok &= want
r2 = roles["nohold"] >= 1 and roles["slowdown"] >= 1
if not r2: print(f"   pod lives by role: {roles} (need >= 1 of each)")
ok &= r2
print(f"STEPCHECK {kind}: {'OK' if ok else 'NOT OK'} (run-log calls {len(calls)}; pod lives baseline/truth {roles['nohold']}, slowdown {roles['slowdown']})")
sys.exit(0 if ok else 1)
