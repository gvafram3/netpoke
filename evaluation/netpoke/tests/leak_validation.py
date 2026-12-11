#!/usr/bin/env python3
"""Leak validation with variable-rate traffic, placebo windows and a per-pause distribution (analysis plan section 6, supervisor point 6).
Same node-level 'pod' as kernel_leak_test.py (run topo_leak.sh first), but:
  * the pod's traffic follows PATTERN = constant | bursty | ramp | poisson  (pod_sender.py)
  * cycles alternate between a REAL pause (SIGSTOP, plus the plug block/release when HOLD=1) and a PLACEBO window (same timing, nothing paused)
  * every test window has its own running reference window just before it; no window overlaps another (checked, must be 0 overlaps)
  * results are per-pause quartiles, the placebo quartiles (the estimator's own noise for this pattern) and a plain verdict (leak_est.py)
Run as root on a Linux node:  sudo bash topo_leak.sh && sudo PATTERN=bursty HOLD=0 python3 leak_validation.py
Env: PATTERN SEED(1) HOLD(0|1) PAUSE_MS(50) CYCLES(40, even) LIMIT(plug bytes; default 100000 = the deployed value)
Exit code 3 = sch_plug unavailable (HOLD=1 only)."""
import socket, struct, subprocess, sys, os, time, signal, threading, re
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from leak_est import analyze, verdict

PATTERN = os.environ.get("PATTERN", "constant"); SEED = int(os.environ.get("SEED", "1")); HOLD = os.environ.get("HOLD", "0") == "1"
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
def sink():
    l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); l.bind(("10.0.0.1", 9200)); l.listen(1)
    c, _ = l.accept()
    while not peer_stop: c.recv(65536)               # fast sink: the pod's own pattern, not the sink, sets the rate
threading.Thread(target=sink, daemon=True).start(); threading.Thread(target=sniffer, daemon=True).start()
pod = subprocess.Popen(NS + ["python3", "-u", os.path.join(HERE, "pod_sender.py"), PATTERN, str(SEED), "10.0.0.1", "9200"], preexec_fn=os.setsid)
pgid = os.getpgid(pod.pid); time.sleep(1.5)

cycles = []; W = PAUSE_MS / 1000
for i in range(CYCLES):
    kind = "pause" if i % 2 == 0 else "placebo"
    time.sleep(SETTLE); r0 = time.time(); time.sleep(W); r1 = time.time(); time.sleep(0.02)
    if kind == "pause":
        if HOLD: tc("qdisc", "change", "dev", DEV, "root", "plug", "block")
        os.killpg(pgid, signal.SIGSTOP); p0 = time.time(); time.sleep(W); p1 = time.time(); os.killpg(pgid, signal.SIGCONT)
        if HOLD: tc("qdisc", "change", "dev", DEV, "root", "plug", "release_indefinite")
    else:
        p0 = time.time(); time.sleep(W); p1 = time.time()
    cycles.append({"ref": (r0, r1), "win": (p0, p1), "kind": kind})
drops, backlog = qstats() if HOLD else (None, None)
stop_sniff = True; peer_stop = True; time.sleep(0.2)
try: os.killpg(pgid, signal.SIGCONT); os.killpg(pgid, signal.SIGKILL)
except Exception: pass

res = analyze(pkts, cycles, guard=GUARD); f = lambda q: " / ".join(f"{x:.1f}" for x in q)
print(f"\npattern={PATTERN} hold={'ON (sch_plug, limit %d B)' % LIMIT if HOLD else 'off (SIGSTOP only)'} pause={PAUSE_MS}ms cycles={CYCLES} (half pause, half placebo)")
print(f"overlapping windows: {res['overlaps']}   (must be 0)")
for k in ("pause", "placebo"):
    r = res[k]; print(f"{k:8} n={r['n']:3d}  window/reference %  min / q1 / median / q3 / max = {f(r['quartiles'])}   aggregate {r['aggregate']:.1f}%")
print("VERDICT:", verdict(res))
if HOLD: print(f"plug qdisc after run: dropped={drops} backlog={backlog}")
pq, bq = res["pause"]["quartiles"], res["placebo"]["quartiles"]
print("RESULT pattern=%s hold=%d pause_ms=%d seed=%d n_pause=%d n_placebo=%d pause_q=%s placebo_q=%s pause_agg=%.1f placebo_agg=%.1f overlaps=%d dropped=%s" % (
    PATTERN, int(HOLD), PAUSE_MS, SEED, res["pause"]["n"], res["placebo"]["n"], "/".join(f"{x:.1f}" for x in pq), "/".join(f"{x:.1f}" for x in bq),
    res["pause"]["aggregate"], res["placebo"]["aggregate"], res["overlaps"], drops if HOLD else "NA"))
