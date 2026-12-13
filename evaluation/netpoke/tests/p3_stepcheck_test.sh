#!/bin/bash
# Known-answer test of control/p3_stepcheck.py (open item 1, fix A) with synthetic run logs and service2 pod logs in the real formats
# (main.py '[exp] step=' lines, run.sh override line, Poker/net_hold/node_hold lines, SLOWPOKE_DELAY_MICROS env line).
#   tests/p3_stepcheck_test.sh            (makes a temp dir)
# P3 attempt 3: every case runs with --arm-start 2026-12-13T09:00:00Z --known <case>/podlogs; index.tsv files come from p3_mkindex.py
# (created 10:00 for every pod, 08:59 = before the arm start for the stray pods 'zzz' / 'yyy').
CHK="$(cd "$(dirname "$0")/../control" && pwd)/p3_stepcheck.py"; MKI="$(cd "$(dirname "$0")" && pwd)/p3_mkindex.py"; W=$(mktemp -d); cd "$W" || exit 1
python3 - <<'EOF'
import os
OV = "        [run.sh] deploying from /home/ubuntu/slowpoke/evaluation/mutex/yamls/nohold (SLOWPOKE_YAML_SUBDIR override)"
def runlog(steps, ov=None):
    out = ["[test.py] Running baseline experiment"]
    for i, s in enumerate(steps):
        out.append(f"    [exp] step={s} yamls={'arm' if s == 'slowdown' else 'nohold (nohold)'}")
        want = s != "slowdown" if ov is None else ov[i]
        if want: out.append(OV)
        out += ["        [run.sh] Deploying all services", "        stop time: 10.0"]
    return "\n".join(out) + "\n"
STEPS = ["baseline", "truth", "slowdown", "truth", "slowdown", "truth", "slowdown"]
def pod(delay, n, A=False, B=False, fifo=True, delayline=True, Bfail=0):
    L = []
    if B: L.append("nodehold: connected to /run/netpoke/noded.sock")
    if A: L.append("netpoke: sch_plug ready on eth0 (limit=100000)")
    if fifo: L.append("FIFO created")
    if delayline: L.append(f"SLOWPOKE_DELAY_MICROS={delay}")
    for i in range(n):
        s = 100 + i * 0.1
        if B: L.append(f"nodehold: hold n={i+1} took_ns=60000 uptime_s={s:.6f}")
        if A: L.append(f"netpoke: hold via=netlink took_ns=60000 uptime_s={s:.3f}")
        L += [f"poker: pause_start uptime_s={s:.3f}", f"poker: pause_end uptime_s={s+0.02:.3f}"]
        if A: L.append(f"netpoke: release via=netlink took_ns=50000 uptime_s={s+0.02:.3f}")
        if B: L.append(f"nodehold: release took_ns=50000 uptime_s={s+0.02:.6f}")
    L += ["nodehold: FAILED hold answer=E (x) took_ns=1 uptime_s=1 fails=1"] * Bfail
    return "\n".join(L) + "\n"
def case(name, kind, lives, rl=None):
    os.makedirs(f"{name}/podlogs/arm")
    open(f"{name}/kind", "w").write(kind); open(f"{name}/run.log", "w").write(rl if rl is not None else runlog(STEPS))
    for i, (tag, txt) in enumerate(lives):
        open(f"{name}/podlogs/arm/20261213T10{i:02d}00Z_{tag}_service2-abc{i}-x{i}.log", "w").write(txt)
nh = lambda **k: ("pre-redeploy", pod(0, 300, **k))
AB = lambda **k: ("pre-redeploy", pod(200, 340, A=True, B=True, **k))
case("holdAB_good", "holdAB", [nh(), nh(), AB(), nh(), AB(), nh(), AB()])
case("holdA_good", "holdA", [nh(), nh(), ("x", pod(200, 340, A=True)), nh(), ("x", pod(120, 330, A=True))])
case("freeze_good", "freeze", [nh(), nh(), ("x", pod(200, 340)), nh(), ("x", pod(20, 360))])
case("truth_with_A_hold", "holdAB", [nh(), ("x", pod(0, 300, A=True)), AB()])
case("truth_with_B_hold", "holdAB", [nh(), ("x", pod(0, 300, B=True)), AB()])
case("truth_no_pauses", "holdAB", [nh(), ("x", pod(0, 0)), AB()])
case("slowdown_B_missing", "holdAB", [nh(), nh(), ("x", pod(200, 340, A=True))])
case("slowdown_B_failed", "holdAB", [nh(), nh(), AB(Bfail=1)])
case("holdA_slowdown_no_A", "holdA", [nh(), nh(), ("x", pod(200, 340))])
case("freeze_slowdown_with_A", "freeze", [nh(), nh(), ("x", pod(200, 340, A=True))])
case("no_delay_line", "holdAB", [nh(), ("x", pod(0, 300, delayline=False)), AB()])
case("start_lost", "holdAB", [nh(), ("x", pod(0, 300, fifo=False)), AB()])
case("runlog_truth_no_override", "holdAB", [nh(), nh(), AB()], runlog(STEPS, [True, False, False, True, False, True, False]))
case("runlog_slowdown_override", "holdAB", [nh(), nh(), AB()], runlog(STEPS, [True, True, True, True, False, True, False]))
case("runlog_fix_inactive", "holdAB", [nh(), nh(), AB()], "[test.py] Running baseline experiment\n        stop time: 10.0\n")
# previous arm's terminating pod (a slowdown pod with holds) filed first into this arm's folder: excluded as in p3_check.py
case("stray_prev_arm", "freeze", [nh(), nh(), ("x", pod(200, 340)), nh(), ("x", pod(20, 360))])
os.makedirs("stray_prev_arm/podlogs/prev")
for d in ("stray_prev_arm/podlogs/prev/20261213T085900Z_arm-end_service2-zzz-zz.log", "stray_prev_arm/podlogs/arm/20261213T090005Z_pre-redeploy_service2-zzz-zz.log"):
    open(d, "w").write(pod(20, 300, A=True, B=True))
# attempt 3: the same stray pod without an earlier saved copy (unmatched), and with a copy that differs -> both must fail
case("stray_unmatched", "freeze", [nh(), nh(), ("x", pod(200, 340)), nh(), ("x", pod(20, 360))])
open("stray_unmatched/podlogs/arm/20261213T090005Z_pre-redeploy_service2-zzz-zz.log", "w").write(pod(20, 300, A=True, B=True))
case("stray_copy_differs", "freeze", [nh(), nh(), ("x", pod(200, 340)), nh(), ("x", pod(20, 360))])
os.makedirs("stray_copy_differs/podlogs/prev")
open("stray_copy_differs/podlogs/prev/20261213T085900Z_leak_service2-zzz-zz.log", "w").write(pod(20, 299, A=True, B=True))
open("stray_copy_differs/podlogs/arm/20261213T090005Z_pre-redeploy_service2-zzz-zz.log", "w").write(pod(20, 300, A=True, B=True))
# attempt 3: a capture-session ('leak') copy matches too
case("stray_prev_capture", "freeze", [nh(), nh(), ("x", pod(200, 340)), nh(), ("x", pod(20, 360))])
os.makedirs("stray_prev_capture/podlogs/prevleak")
for d in ("stray_prev_capture/podlogs/prevleak/20261213T085900Z_leak_service2-yyy-yy.log", "stray_prev_capture/podlogs/arm/20261213T090005Z_pre-redeploy_service2-yyy-yy.log"):
    open(d, "w").write(pod(200, 256, A=True))
EOF
for c in */; do python3 "$MKI" "$c" 2026-12-13T10:00:00Z zzz 2026-12-13T08:59:00Z; done
python3 "$MKI" stray_prev_capture 2026-12-13T10:00:00Z yyy 2026-12-13T08:59:00Z
# attempt 3: no creation time -> not attributable
cp -r freeze_good no_created; sed -i 's/\t2026-12-13T10:00:00Z$/\t/' no_created/podlogs/arm/index.tsv
pass=0; n=0
for c in holdAB_good:0 holdA_good:0 freeze_good:0 stray_prev_arm:0 stray_prev_capture:0 stray_unmatched:1 stray_copy_differs:1 no_created:1 truth_with_A_hold:1 truth_with_B_hold:1 truth_no_pauses:1 slowdown_B_missing:1 \
         slowdown_B_failed:1 holdA_slowdown_no_A:1 freeze_slowdown_with_A:1 no_delay_line:1 start_lost:1 runlog_truth_no_override:1 \
         runlog_slowdown_override:1 runlog_fix_inactive:1; do
  nm=${c%%:*}; want=${c##*:}; n=$((n+1))
  python3 "$CHK" --arm-start 2026-12-13T09:00:00Z --known $nm/podlogs "$(cat $nm/kind)" $nm/run.log $nm/podlogs/arm > $nm/out.txt; got=$?
  [ $got = $want ] && { r=PASS; pass=$((pass+1)); } || r=FAIL
  echo "$r $nm (exit $got, expected $want): $(tail -1 $nm/out.txt)"
done
# without --arm-start the checker refuses (exit 2)
n=$((n+1)); python3 "$CHK" freeze freeze_good/run.log freeze_good/podlogs/arm > noarg.txt 2>&1; got=$?
[ $got = 2 ] && { pass=$((pass+1)); r=PASS; } || r=FAIL; echo "$r no --arm-start (exit $got, expected 2): $(tail -1 noarg.txt)"
grep -h "FOREIGN\|NOT ATTRIBUTABLE" */out.txt | sed 's/^/   /'
echo "$pass/$n passed"; [ $pass = $n ]
