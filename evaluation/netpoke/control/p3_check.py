#!/usr/bin/env python3
"""Amendment 3 P3: point-B validity check for every pod life of one holdAB arm.

  p3_check.py HELPER_LOG PODLOG_DIR [EXTRA_POD_LOG ...]

Pod logs of another arm's terminating pod are excluded and listed (see below).
Each saved service2 log (one file = one pod life, from save_pod_logs.sh, plus e.g. the leak session's pod log) is checked with
check_nodehold.py in the window [first uptime_s in that log - 0.01 s, last uptime_s + 0.01 s] with --tol 0 (whole pod life: exact
counts, the approved rule). A pod log without Poker's first line ('FIFO created') before its first pause marker is incomplete and counts as
not verifiable. Prints one line per pod life (counts, VALID/INVALID, close-time and hold-vs-pause reports) and a summary.
Pod lives without any Poker pause (the baseline and ground-truth steps redeploy too) cannot be VALID by check_nodehold's rule
('no Poker pauses'); they are counted as NO-PAUSE-CLEAN when the helper also logged 0 holds and there are 0 FAIL / auto-release /
disconnect-release / nodehold FAILED lines in their window, otherwise NO-PAUSE-NOT-CLEAN.
Arm-wide: the helper's total hold count must equal the total Poker pauses over all checked pod lives, and the helper log must hold no
FAIL / WITHOUT-hold / auto-release / disconnect-release line.
Exit 0 only if the arm-wide check is OK, every pod life with pauses is VALID, every pod life without pauses is NO-PAUSE-CLEAN, and at least one pod life paused.

  p3_check.py --holds-slowdown-only HELPER_LOG PODLOG_DIR [EXTRA_POD_LOG ...]     (open item 1, fix A)
With fix A the baseline and ground-truth steps deploy without the hook but still pause. A pod life whose SLOWPOKE_DELAY_MICROS is 0 is
then a NO-HOLD step: it is NOHOLD-STEP-CLEAN only if, in its window, the helper logged 0 holds and 0 FAIL / auto / disconnect lines and
the pod log has 0 'nodehold:' lines; its pauses are NOT added to the arm-wide pause total. A pod life without a SLOWPOKE_DELAY_MICROS line
is NOT VERIFIABLE in this mode. Without the flag: unchanged."""
import glob, os, re, subprocess, sys

args = sys.argv[1:]; SLOWONLY = bool(args) and args[0] == "--holds-slowdown-only"
if SLOWONLY: args = args[1:]
helper, pdir, extra = args[0], args[1], args[2:]
CHK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_nodehold.py")
UP = re.compile(r"uptime_s=([0-9.]+)")
files = sorted(f for f in glob.glob(os.path.join(pdir, "*.log"))) + extra
if not files: print(f"NO pod logs in {pdir}"); sys.exit(1)
# A pod of the PREVIOUS arm can still be terminating when this arm's first step saves pod logs (seen in P3, 2026-12-12: pf20_holdA's
# last pod saved again 5 s later as fqc_holdAB's first 'pre-redeploy' log). Such a log is EXCLUDED, and listed, only when the same pod
# name was also saved as an 'arm-end' log in ANOTHER folder next to PODLOG_DIR (i.e. it belongs to another arm). Nothing else is excluded.
NAME = re.compile(r"^\d{8}T\d{6}Z_(.+?)_(service2-[a-z0-9-]+)\.log$")
other_armend = set()
for d in glob.glob(os.path.join(os.path.dirname(os.path.abspath(pdir.rstrip("/"))), "*")):
    if os.path.abspath(d) == os.path.abspath(pdir.rstrip("/")) or not os.path.isdir(d): continue
    for g in glob.glob(os.path.join(d, "*.log")):
        m = NAME.match(os.path.basename(g))
        if m and m.group(1) == "arm-end": other_armend.add((m.group(2), os.path.basename(d)))
kept = []
for f in files:
    m = NAME.match(os.path.basename(f))
    hit = [d for n, d in other_armend if m and n == m.group(2)] if f not in extra else []
    if hit: print(f"{os.path.basename(f)}: EXCLUDED (previous arm's pod: also saved as the arm-end log of {hit[0]})")
    else: kept.append(f)
files = kept
nvalid = nclean = npause = tot_pauses = 0; flags = 0
for f in files:
    lines = open(f, errors="replace").read().splitlines()
    ts = [float(m.group(1)) for l in lines for m in [UP.search(l)] if m and (l.startswith("poker:") or l.startswith("nodehold:"))]
    name = os.path.basename(f)
    # complete = Poker's start line 'FIFO created' (stdout) appears BEFORE the first pause marker. It need not be line 1: in hold pods the
    # stderr lines 'netpoke: sch_plug ready' / 'nodehold: connected' can be merged in front of it (seen in P3, 2026-12-12). A log whose
    # start was cut (e.g. by kubelet rotation) has no 'FIFO created' before its first pause, so it stays NOT VERIFIABLE.
    first_pause = next((i for i, l in enumerate(lines) if l.startswith("poker: pause_start")), len(lines))
    if "FIFO created" not in lines[:first_pause]:
        print(f"{name}: NOT VERIFIABLE (no 'FIFO created' before the first pause marker: start lost)"); continue
    if not ts:   # no timed Poker line = no pause and no hold in this pod life (ground-truth / baseline steps)
        nf = sum("nodehold: FAILED" in l for l in lines)
        print(f"{name}: {'NO-PAUSE-CLEAN' if nf == 0 else 'NO-PAUSE-NOT-CLEAN'}   (no pause markers; nodehold FAILED lines: {nf})")
        nclean += nf == 0; continue
    dm = next((re.search(r"SLOWPOKE_DELAY_MICROS=(-?[0-9.]+)", l) for l in lines if l.startswith("SLOWPOKE_DELAY_MICROS=")), None)
    if SLOWONLY and not dm:
        print(f"{name}: NOT VERIFIABLE (no SLOWPOKE_DELAY_MICROS line; --holds-slowdown-only needs it)"); continue
    nohold_step = SLOWONLY and float(dm.group(1)) <= 0
    r = subprocess.run([sys.executable, CHK, "--helper-log", helper, "--poker-log", f, "--from", f"{min(ts) - 0.01:.6f}",
                        "--to", f"{max(ts) + 0.01:.6f}", "--tol", "0"], capture_output=True, text=True)
    out = r.stdout.strip().splitlines()
    verdict = out[-1] if out else "NO OUTPUT " + r.stderr.strip()[:200]
    counts = next((l for l in out if l.startswith("counts:")), "")
    rep = [l.strip() for l in out if l.startswith("report") or l.strip().startswith("FLAG")]
    cnt = dict((k, int(v)) for k, v in re.findall(r"(\w+)=(\d+)", counts))
    if nohold_step:   # fix A: baseline / ground-truth step deployed without the hook; Poker still pauses, point B must stay untouched
        nb = sum(l.startswith("nodehold:") for l in lines)
        bad = cnt.get("helper_holds", 0) + sum(cnt.get(k, 0) for k in ("helper_fail", "helper_auto", "helper_disc")) + nb if cnt else 1
        print(f"{name}: {'NOHOLD-STEP-CLEAN' if bad == 0 else 'NOHOLD-STEP-NOT-CLEAN'}   pauses={cnt.get('poker_pauses', '?')} "
              f"helper_holds={cnt.get('helper_holds', '?')} nodehold_lines={nb}")
        nclean += bad == 0; continue
    if cnt and cnt.get("poker_pauses", 0) == 0:
        bad = cnt.get("helper_holds", 0) + sum(cnt.get(k, 0) for k in ("helper_fail", "helper_auto", "helper_disc", "poker_failed"))
        print(f"{name}: {'NO-PAUSE-CLEAN' if bad == 0 else 'NO-PAUSE-NOT-CLEAN'}   {counts}")
        nclean += bad == 0; continue
    npause += 1; tot_pauses += cnt.get("poker_pauses", 0)
    print(f"{name}: {verdict}   holds={cnt.get('helper_holds', '?')} pauses={cnt.get('poker_pauses', '?')}")
    for l in rep: print(f"     {l}")
    if verdict == "VALID": nvalid += 1
    flags += sum("FLAG" in l for l in rep)
# arm-wide accounting: every helper hold must belong to a logged pause, and the helper log must have no failure line at all
H = [l for l in open(helper, errors="replace").read().splitlines() if l.startswith("noded:")]
h_holds = sum(" hold client=" in l and " dup " not in l for l in H)
h_bad = sum(any(k in l for k in (" FAIL ", "WITHOUT hold", " auto-release ", " disconnect-release ")) for l in H)
arm_ok = h_holds == tot_pauses and h_bad == 0
print(f"ARM-WIDE helper holds {h_holds} vs Poker pauses {tot_pauses} (all pod lives checked); helper failure/auto/disconnect lines {h_bad}: "
      f"{'OK' if arm_ok else 'NOT OK'}")
nnp = len(files) - npause
print(f"SUMMARY pod lives: {len(files)}; with pauses {npause}: VALID {nvalid}, not valid {npause - nvalid}; "
      f"{'no-hold steps or without pauses' if SLOWONLY else 'without pauses'} {nnp}: clean {nclean}, "
      f"not clean or not verifiable {nnp - nclean}; report lines with FLAG: {flags}")
sys.exit(0 if npause > 0 and nvalid == npause and nclean == nnp and arm_ok else 1)
