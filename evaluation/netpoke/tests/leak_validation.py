#!/usr/bin/env python3
"""Leak validation with variable-rate traffic, placebo windows and a per-pause distribution (analysis plan section 6, supervisor point 6).
Same node-level 'pod' as kernel_leak_test.py (run topo_leak.sh first), but:
  * the pod's traffic follows PATTERN = constant | bursty | ramp | poisson  (pod_sender.py)
  * cycles alternate between a REAL pause (SIGSTOP, plus the plug block/release when HOLD=1) and a PLACEBO window (same timing, nothing paused)
  * every test window has its own running reference window just before it; no window overlaps another (checked, must be 0 overlaps)
  * results are per-pause quartiles, the placebo quartiles (the estimator's own noise for this pattern) and a plain verdict (leak_est.py)
Run as root on a Linux node:  sudo bash topo_leak.sh && sudo PATTERN=bursty HOLD=0 python3 leak_validation.py
Env: PATTERN SEED(1) HOLD(0|1) PAUSE_MS(50) CYCLES(40, even) LIMIT(plug bytes; default 100000 = the deployed value)
     NSEND(1) PAUSE_N(=NSEND): NSEND equal senders run, only PAUSE_N of them are stopped in a real pause, so the TRUE leak is known:
     100*(NSEND-PAUSE_N)/NSEND percent of the running rate (HOLD=0 only; with HOLD=1 the plug blocks every sender). This checks the estimator
     against a known answer for each traffic pattern; with NSEND=1 the true leak is 0 (nothing queued downstream in this simple topology).
Exit code 3 = sch_plug unavailable (HOLD=1 only)."""
import socket, struct, subprocess, sys, os, time, signal, threading, re
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from leak_est import analyze, verdict

PATTERN = os.environ.get("PATTERN", "constant"); SEED = int(os.environ.get("SEED", "1")); HOLD = os.environ.get("HOLD", "0") == "1"
NSEND = int(os.environ.get("NSEND", "1")); PAUSE_N = int(os.environ.get("PAUSE_N", str(NSEND)))
EXPECTED = 100.0 * (NSEND - PAUSE_N) / NSEND
PAUSE_MS = int(os.environ.get("PAUSE_MS", "50")); CYCLES = int(os.environ.get("CYCLES", "40")); LIMIT = int(os.environ.get("LIMIT", "100000"))
SETTLE = max(0.2, 4 * PAUSE_MS / 1000)          # quiet time between cycles so the burst after a release never falls into the next reference window
GUARD = 0.003; POD_IP = "10.0.0.2"; DEV = "veth1"; NS = ["ip", "netns", "exec", "ns1"]
HERE = os.path.dirname(os.path.abspath(__file__))

def tc(*a, check=True):
    r = subprocess.run(NS + ["tc"] + list(a), capture_output=True, text=True)
    if check and r.returncode: return None, (r.stderr or r.stdout).strip()
    return r.stdout, None
def qstats():
    out, _ = tc("-s", "qdisc", "show", "dev", DEV, check=False)
    m = re.search(r"dropped (\d+)", out or ""); b = re.search(r"backlog (\S+)", out or "")
    return (int(m.group(1)) if m else None, b.group(1) if b else None)

if HOLD:
    out, err = tc("qdisc", "replace", "dev", DEV, "root", "handle", "1:", "plug", "limit", str(LIMIT))
    if err: print(f"sch_plug NOT AVAILABLE here: {err}"); sys.exit(3)
    _, err = tc("qdisc", "change", "dev", DEV, "root", "plug", "release_indefinite")      # a fresh plug starts blocked
    if err: print("could not release plug:", err); sys.exit(3)

pkts = []; stop_sniff = False; peer_stop = False
def sniffer():
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.bind(("veth0", 0)); s.settimeout(0.05)
    while not stop_sniff:
        try: f = s.recv(70000)
        except socket.timeout: continue
        t = time.time()
        if len(f) < 54 or f[12:14] != b"\x08\x00" or f[23] != 6 or socket.inet_ntoa(f[26:30]) != POD_IP: continue
        ihl = (f[14] & 15) * 4; tot = struct.unpack("!H", f[16:18])[0]; doff = (f[14 + ihl + 12] >> 4) * 4
        pay = max(tot - ihl - doff, 0); pkts.append((t, pay > 0, pay))
def serve(c):
    try:
        while not peer_stop:
            if not c.recv(65536): break              # fast sink: the pod's own pattern, not the sink, sets the rate
    except OSError: pass                              # connection reset when the sender is killed at the end of the run
def sink():
    l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); l.bind(("10.0.0.1", 9200)); l.listen(8)
    for _ in range(NSEND):
        c, _a = l.accept(); threading.Thread(target=serve, args=(c,), daemon=True).start()
threading.Thread(target=sink, daemon=True).start(); threading.Thread(target=sniffer, daemon=True).start()
pods = [subprocess.Popen(NS + ["python3", "-u", os.path.join(HERE, "pod_sender.py"), PATTERN, str(SEED + k), "10.0.0.1", "9200"], preexec_fn=os.setsid) for k in range(NSEND)]
pgids = [os.getpgid(p.pid) for p in pods]; time.sleep(1.5)
def sig(which, n):
    for g in pgids[:n]: os.killpg(g, which)

cycles = []; W = PAUSE_MS / 1000
for i in range(CYCLES):
    kind = "pause" if i % 2 == 0 else "placebo"
    time.sleep(SETTLE); r0 = time.time(); time.sleep(W); r1 = time.time(); time.sleep(0.02)
    if kind == "pause":
        if HOLD: tc("qdisc", "change", "dev", DEV, "root", "plug", "block")
        sig(signal.SIGSTOP, PAUSE_N); p0 = time.time(); time.sleep(W); p1 = time.time(); sig(signal.SIGCONT, PAUSE_N)
        if HOLD: tc("qdisc", "change", "dev", DEV, "root", "plug", "release_indefinite")
    else:
        p0 = time.time(); time.sleep(W); p1 = time.time()
    cycles.append({"ref": (r0, r1), "win": (p0, p1), "kind": kind})
drops, backlog = qstats() if HOLD else (None, None)
stop_sniff = True; peer_stop = True; time.sleep(0.2)
for g in pgids:
    try: os.killpg(g, signal.SIGCONT); os.killpg(g, signal.SIGKILL)
    except Exception: pass

res = analyze(pkts, cycles, guard=GUARD); f = lambda q: " / ".join(f"{x:.1f}" for x in q)
print(f"\npattern={PATTERN} hold={'ON (sch_plug, limit %d B)' % LIMIT if HOLD else 'off (SIGSTOP only)'} pause={PAUSE_MS}ms cycles={CYCLES} (half pause, half placebo)")
print(f"overlapping windows: {res['overlaps']}   (must be 0)")
print(f"senders={NSEND} paused per pause={PAUSE_N}  -> known true leak = {EXPECTED:.0f}% of the running rate" + ("" if not HOLD else "  (HOLD=1 blocks all senders: true leak 0)"))
for k in ("pause", "placebo"):
    r = res[k]; print(f"{k:8} n={r['n']:3d}  window/reference %  min / q1 / median / q3 / max = {f(r['quartiles'])}   aggregate {r['aggregate']:.1f}%")
print("VERDICT:", verdict(res))
if NSEND > 1 and not HOLD:
    pa, pl = res['pause']['aggregate'], res['placebo']['aggregate']
    print(f"KNOWN-ANSWER: pause aggregate {pa:.1f}% vs true {EXPECTED:.0f}% -> error {pa-EXPECTED:+.1f} points; placebo aggregate {pl:.1f}% (should be 100%) -> estimator drift {pl-100:+.1f} points")
if HOLD: print(f"plug qdisc after run: dropped={drops} backlog={backlog}")
pq, bq = res["pause"]["quartiles"], res["placebo"]["quartiles"]
print("RESULT pattern=%s hold=%d pause_ms=%d seed=%d n_pause=%d n_placebo=%d pause_q=%s placebo_q=%s pause_agg=%.1f placebo_agg=%.1f overlaps=%d dropped=%s expected=%.0f nsend=%d pause_n=%d" % (
    PATTERN, int(HOLD), PAUSE_MS, SEED, res["pause"]["n"], res["placebo"]["n"], "/".join(f"{x:.1f}" for x in pq), "/".join(f"{x:.1f}" for x in bq),
    res["pause"]["aggregate"], res["placebo"]["aggregate"], res["overlaps"], drops if HOLD else "NA", 0.0 if HOLD else EXPECTED, NSEND, PAUSE_N))
