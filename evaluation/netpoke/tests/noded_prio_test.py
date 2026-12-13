#!/usr/bin/env python3
"""Amendment 3 open item 2, SIDE TEST part 1 (spare machine; declared in AMENDMENT3_DRAFT.md before it runs): does running the point-B
helper at a high CPU priority cut the extra hold time (close + hold longer than pause), with zero failures?

    sudo python3 noded_prio_test.py [pauses_per_block=150] [pause_ms=3]
    (folder: noded_test.py, netpoke_noded = the cluster's static build, poker_new, check_nodehold.py, extra_hold.py, leak_est.py)

Uses noded_test.py's own topology, helper and Poker start code (its function definitions only, loaded without running its tests): netns
'pod' -> host vq0 (htb 1:10 100 Mbit/s -> LEAF) -> netns 'peer'; real Poker (hook on) pausing through its FIFO, as the SlowPoke runtime.
Grid: leaf {tbf gate -> fq_codel, plug 1514000 B} x load {idle, busy = one CPU-burning process per CPU at normal priority} x priority
{none, fifo50 = chrt -f 50, nice-20 = nice -n -20}. Per leaf x load: 6 blocks in the order none fifo50 nice-20 nice-20 fifo50 none; each
block = a fresh helper under that priority (read back with chrt -p / ps) + a fresh Poker + N pauses of pause_ms, 20 ms apart.
Per block: extra_hold.py (close, hold - pause, extra % of pause, as on the cluster); failures = helper FAIL / auto-release / disconnect lines,
Poker 'nodehold: FAILED' lines, check_nodehold.py not VALID (whole block, --tol 0), helper exit without restore_open=OK.
Prints one line per block and, per leaf x load x priority, the pooled extra % and extra ms per pause. Decides nothing (the cluster decides)."""
import os, re, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
src = open(os.path.join(HERE, "noded_test.py")).read().split("# ---------------- T1")[0]
exec(compile(src, "noded_test.py(defs)", "exec"))          # sh, topo, start_poker, pause, stop_poker, stop_helper, cleanup_procs, OUT, SOCK...
N = int(sys.argv[1]) if len(sys.argv) > 1 else 150; PMS = float(sys.argv[2]) if len(sys.argv) > 2 else 3.0
PRE = {"none": [], "fifo50": ["chrt", "-f", "50"], "nice-20": ["nice", "-n", "-20"]}
EH = os.path.join(HERE, "extra_hold.py"); CHK = os.path.join(HERE, "check_nodehold.py")

def helper_prio(mode, tag, prio):
    log = f"{OUT}/{tag}.noded.log"
    if os.path.exists(log): os.rename(log, log + f".old{int(time.time())}")
    os.makedirs(SOCKDIR, exist_ok=True)
    p = subprocess.Popen(PRE[prio] + [NODED, "--dev", "vq0", "--mode", mode, "--sock", SOCK, "--log", log])
    for _ in range(50):
        if os.path.exists(log) and "ready" in open(log).read(): break
        time.sleep(0.05)
    pid = subprocess.run(["pgrep", "-n", "-x", "netpoke_noded"], capture_output=True, text=True).stdout.strip()
    pol = subprocess.run(["chrt", "-p", pid], capture_output=True, text=True).stdout.replace("\n", " ").strip()
    ni = subprocess.run(["ps", "-o", "ni=", "-p", pid], capture_output=True, text=True).stdout.strip()
    return p, log, f"{pol} nice={ni}"

def block(leaf, mode, load, prio, k):
    tag = f"prio_{leaf}_{load}_{prio}_{k}"
    hp, hlog, readback = helper_prio(mode, tag, prio)
    pp, plog, wr, rec = start_poker(PNEW, tag, SOCK)
    done = 0
    for _ in range(N):
        if pause(wr, rec, int(PMS * 1e6)) is not None: done += 1
        time.sleep(0.02)
    time.sleep(0.2); stop_poker(pp, wr, rec); rc = stop_helper(hp)
    H = open(hlog, errors="replace").read(); P = open(plog, errors="replace").read()
    restore = "restore_open=OK" in H.strip().splitlines()[-1] if H.strip() else False
    hbad = sum(any(x in l for x in (" FAIL ", "WITHOUT hold", " auto-release ", " disconnect-release ")) for l in H.splitlines())
    pbad = P.count("nodehold: FAILED")
    chk = subprocess.run([sys.executable, CHK, "--helper-log", hlog, "--poker-log", plog, "--tol", "0"], capture_output=True, text=True).stdout.strip().splitlines()
    valid = bool(chk) and chk[-1].strip() == "VALID"
    os.makedirs(f"{OUT}/empty", exist_ok=True)
    eh = subprocess.run([sys.executable, EH, hlog, f"{OUT}/empty", plog], capture_output=True, text=True).stdout.strip().splitlines()[-1].split()
    n, sp, sc, sd = int(eh[-5]), float(eh[-4]), float(eh[-3]), float(eh[-2])
    fails = (done != N) + (not restore) + hbad + pbad + (not valid)
    print(f"BLOCK {leaf:>4} {load:>4} {prio:>7} #{k}: pauses {done}/{N} matched {n} | close {sc / max(n, 1):.3f} ms/pause, hold-pause "
          f"{sd / max(n, 1):.3f} ms/pause, extra {100 * (sc + sd) / sp if sp else float('nan'):.2f}% of {sp:.0f} ms | check_nodehold "
          f"{'VALID' if valid else 'NOT VALID'} restore={'OK' if restore else 'NO'} helper_bad={hbad} poker_failed={pbad} | {readback}", flush=True)
    return n, sp, sc, sd, fails

if os.geteuid() != 0: sys.exit("run as root")
print("kernel", os.uname().release, "cpus", os.cpu_count(), f"blocks of {N} pauses of {PMS} ms", flush=True)
summary = []
for leaf, mode in (("tbf", "tbfgate"), ("plug", "plug")):
    for load in ("idle", "busy"):
        topo(leaf); burners = []
        if load == "busy":
            burners = [subprocess.Popen([sys.executable, "-c", "while True: pass"]) for _ in range(os.cpu_count())]; time.sleep(1)
        acc = {p: [0, 0.0, 0.0, 0.0, 0] for p in PRE}
        for k, prio in enumerate(("none", "fifo50", "nice-20", "nice-20", "fifo50", "none")):
            r = block(leaf, mode, load, prio, k)
            for i in range(5): acc[prio][i] += r[i]
        for b in burners: b.kill()
        for prio, (n, sp, sc, sd, f) in acc.items():
            summary.append(f"POOLED {leaf:>4} {load:>4} {prio:>7}: {n} pauses, extra {100 * (sc + sd) / sp:.2f}% of pause time, "
                           f"{(sc + sd) / n:.3f} ms/pause (close {sc / n:.3f} + hold-pause {sd / n:.3f}), failures {f}")
cleanup_procs()
for c in ("ip netns del pod", "ip netns del peer", "ip link del vq0", "ip link del vp0"): sh(c + " 2>/dev/null", check=False)
print("\n".join(summary))
