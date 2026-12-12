#!/usr/bin/env python3
"""Two-point hold bake-off on ONE Linux machine (Amendment 3, step P0). Run as root. No cluster involved.

Topology built by this script (mirrors pod -> node -> wire):
    netns 'pod' (10.1.1.2, vp1)  ->  host (vp0 | forwards | vq0, bottleneck here)  ->  netns 'peer' (10.1.2.2, vq1, sink)
    Point A = sch_plug at the root of vp1 inside 'pod' (what NetPoke does today).
    Point B = the bottleneck on host vq0: htb class 1:10 at RATE Mbit/s (burst 64000) whose leaf holds the declared bottleneck queue.
Packets are counted on vq0 AFTER the bottleneck (what reaches the 'wire'), so the leak measured here is the leak at the bottleneck.

Known answers (this is why the test is worth running):
    HOLD=0  (SIGSTOP only)     leak = whatever the queues drain; expected large when the bottleneck queue is deep
    HOLD=A  (plug in the pod)  expected about 0 for a shallow queue, large for a deep queue (the Ohio deep-queue failure)
    HOLD=AB (pod plug + bottleneck held)   TRUE leak at the bottleneck = 0. Anything else is a mechanism failure.

MECH (how point B is held):
    tbfgate  htb 1:10 -> tbf (gate, 10gbit when open) -> declared queue.  Hold: tbf rate 8kbit burst 1600 (a full packet costs 1.5 s; tbf resets its tokens on every change, so at most ONE packet leaves per hold).  Keeps the declared queue (fq_codel works).
             Known risk: while closed, tbf drops NEW arrivals larger than its max_size (none expected: the pod plug closes first).
    plugleaf htb 1:10 -> sch_plug used as a byte FIFO (limit = QBYTES).  Hold: plug block.  No drops on hold, but the queue is a byte FIFO,
             so it can stand in for pfifo N (QBYTES = N x 1514) and NOT for fq_codel.
    none     htb 1:10 -> declared queue (no point-B hold possible; use with HOLD=0 or HOLD=A).
Env: MECH(none) HOLD(0|A|AB) QUEUE('pfifo limit 1000' | 'pfifo limit 20' | 'fq_codel') QBYTES(plugleaf only) RATE(100) NFLOW(8)
     PAUSE_MS(50) CYCLES(40, even) SEED(1)
Prints per-pause and placebo quartiles (leak_est.py), drops at every hold point, the backlog of the bottleneck queue just before each
pause (median), the time to the first packet after release, and one RESULT line. Exit 3 = a qdisc this test needs is not available."""
import os, re, signal, socket, struct, subprocess, sys, threading, time, statistics as st
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from leak_est import analyze, verdict

MECH = os.environ.get("MECH", "none"); HOLD = os.environ.get("HOLD", "0"); QUEUE = os.environ.get("QUEUE", "pfifo limit 1000")
QBYTES = int(os.environ.get("QBYTES", "1514000")); RATE = int(os.environ.get("RATE", "100")); NFLOW = int(os.environ.get("NFLOW", "8"))
PAUSE_MS = int(os.environ.get("PAUSE_MS", "50")); CYCLES = int(os.environ.get("CYCLES", "40")); SEED = int(os.environ.get("SEED", "1"))
assert MECH in ("none", "tbfgate", "plugleaf") and HOLD in ("0", "A", "AB"), "bad MECH/HOLD"
assert not (HOLD == "AB" and MECH == "none"), "HOLD=AB needs MECH=tbfgate or plugleaf"
assert not (MECH == "plugleaf" and "fq_codel" in QUEUE), "plugleaf is a byte FIFO and cannot stand in for fq_codel"
HERE = os.path.dirname(os.path.abspath(__file__)); W = PAUSE_MS / 1000; SETTLE = max(0.25, 4 * W); GUARD = 0.003
# tbf passes its 'limit' to a pfifo child (fifo_set_limit), so it must equal the child's own packet limit; ignored for fq_codel
m = re.search(r"limit (\d+)", QUEUE); TBF_LIMIT = m.group(1) if m else "10240"

def sh(cmd, check=True):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and r.returncode: raise RuntimeError(f"{cmd}\n{r.stderr.strip()}")
    return r.stdout
def tq(cmd):  # time one tc toggle (CLI; the cluster version uses netlink, so these times are an upper bound)
    t0 = time.perf_counter(); r = subprocess.run(cmd, shell=True, capture_output=True, text=True); dt = time.perf_counter() - t0
    if r.returncode: print("TOGGLE FAILED:", cmd, r.stderr.strip());
    return dt

# ---------- topology ----------
for c in ("ip netns del pod", "ip netns del peer", "ip link del vp0", "ip link del vq0"): sh(c + " 2>/dev/null", check=False)
sh("ip netns add pod; ip netns add peer; ip link add vp0 type veth peer name vp1; ip link set vp1 netns pod;"
   "ip link add vq0 type veth peer name vq1; ip link set vq1 netns peer;"
   "ip addr add 10.1.1.1/24 dev vp0; ip link set vp0 up; ip addr add 10.1.2.1/24 dev vq0; ip link set vq0 up;"
   "ip netns exec pod sh -c 'ip addr add 10.1.1.2/24 dev vp1; ip link set vp1 up; ip link set lo up; ip route add default via 10.1.1.1';"
   "ip netns exec peer sh -c 'ip addr add 10.1.2.2/24 dev vq1; ip link set vq1 up; ip link set lo up; ip route add default via 10.1.2.1';"
   "sysctl -qw net.ipv4.ip_forward=1")
# MTU-sized packets everywhere (veth would otherwise pass 64 KB GSO super-packets, which makes 'pfifo limit 20' mean 1.3 MB)
for dev, ns in (("vp0", ""), ("vq0", ""), ("vp1", "ip netns exec pod "), ("vq1", "ip netns exec peer ")):
    sh(f"{ns}ethtool -K {dev} tso off gso off gro off 2>/dev/null", check=False)
# bottleneck on vq0
try:
    sh(f"tc qdisc add dev vq0 root handle 1: htb default 10; tc class add dev vq0 parent 1: classid 1:10 htb rate {RATE}mbit ceil {RATE}mbit burst 64000 cburst 64000")
    if MECH == "tbfgate":
        sh(f"tc qdisc add dev vq0 parent 1:10 handle 20: tbf rate 10gbit burst 64000 limit {TBF_LIMIT}; tc qdisc add dev vq0 parent 20:1 handle 30: {QUEUE}")
    elif MECH == "plugleaf":
        sh(f"tc qdisc add dev vq0 parent 1:10 handle 20: plug limit {QBYTES}; tc qdisc change dev vq0 parent 1:10 handle 20: plug release_indefinite")
    else:
        sh(f"tc qdisc add dev vq0 parent 1:10 handle 20: {QUEUE}")
    if HOLD in ("A", "AB"):
        sh("ip netns exec pod tc qdisc replace dev vp1 root handle 1: plug limit 100000; ip netns exec pod tc qdisc change dev vp1 root plug release_indefinite")
except RuntimeError as e:
    print("QDISC SETUP FAILED (not available here?):", e); sys.exit(3)
B_HOLD = {"tbfgate": f"tc qdisc change dev vq0 parent 1:10 handle 20: tbf rate 8kbit burst 1600 limit {TBF_LIMIT}",
          "plugleaf": "tc qdisc change dev vq0 parent 1:10 handle 20: plug block"}.get(MECH)
B_REL = {"tbfgate": f"tc qdisc change dev vq0 parent 1:10 handle 20: tbf rate 10gbit burst 64000 limit {TBF_LIMIT}",
         "plugleaf": "tc qdisc change dev vq0 parent 1:10 handle 20: plug release_indefinite"}.get(MECH)
A_HOLD = "ip netns exec pod tc qdisc change dev vp1 root plug block"; A_REL = "ip netns exec pod tc qdisc change dev vp1 root plug release_indefinite"

def qstat(dev, ns=""):
    out = sh(f"{ns}tc -s qdisc show dev {dev}", check=False); return out
def backlog_bytes():
    out = qstat("vq0"); tot = 0
    for mm in re.finditer(r"backlog (\d+)([KM]?)b", out):
        v = int(mm.group(1)) * {"": 1, "K": 1000, "M": 1000000}[mm.group(2)]; tot = max(tot, v)   # largest = the queue holding the data
    return tot

# ---------- traffic: NFLOW TCP flows pod -> peer, counted on vq0 after the bottleneck ----------
SINK = ("import socket,threading\n"
        "l=socket.socket();l.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);l.bind(('10.1.2.2',9300));l.listen(64)\n"
        "def s(c):\n  try:\n    while c.recv(1<<16): pass\n  except OSError: pass\n"
        "while True:\n  c,_=l.accept();threading.Thread(target=s,args=(c,),daemon=True).start()\n")
sink = subprocess.Popen(["ip", "netns", "exec", "peer", "python3", "-c", SINK]); time.sleep(0.5)
pkts = []; stop = False
def sniffer():
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.bind(("vq0", 0)); s.settimeout(0.05)
    while not stop:
        try: f = s.recv(70000)
        except socket.timeout: continue
        t = time.time()
        if len(f) < 54 or f[12:14] != b"\x08\x00" or f[23] != 6 or f[26:30] != socket.inet_aton("10.1.1.2"): continue
        ihl = (f[14] & 15) * 4; tot = struct.unpack("!H", f[16:18])[0]; doff = (f[14 + ihl + 12] >> 4) * 4
        pay = max(tot - ihl - doff, 0)
        if pay > 0: pkts.append((t, True, pay))
threading.Thread(target=sniffer, daemon=True).start()
pods = [subprocess.Popen(["ip", "netns", "exec", "pod", "python3", "-u", os.path.join(HERE, "pod_sender.py"), "constant", str(SEED + k), "10.1.2.2", "9300"],
                         preexec_fn=os.setsid) for k in range(NFLOW)]
pgids = [os.getpgid(p.pid) for p in pods]; time.sleep(3.0)          # let the flows fill the bottleneck queue
def sig(x):
    for g in pgids: os.killpg(g, x)

cycles = []; bl = []; first_after = []; tog = {"A_hold": [], "B_hold": [], "A_rel": [], "B_rel": []}
for i in range(CYCLES):
    kind = "pause" if i % 2 == 0 else "placebo"
    time.sleep(SETTLE); r0 = time.time(); time.sleep(W); r1 = time.time(); time.sleep(0.02)
    if kind == "pause":
        bl.append(backlog_bytes())
        if HOLD in ("A", "AB"): tog["A_hold"].append(tq(A_HOLD))       # A first: stop new data entering the network
        if HOLD == "AB": tog["B_hold"].append(tq(B_HOLD))              # then B: stop what is already queued at the bottleneck
        sig(signal.SIGSTOP); p0 = time.time(); time.sleep(W); p1 = time.time(); sig(signal.SIGCONT)
        if HOLD == "AB": tog["B_rel"].append(tq(B_REL))
        if HOLD in ("A", "AB"): tog["A_rel"].append(tq(A_REL))
        rel = time.time(); time.sleep(0.05)
        after = [t for t, _, _ in pkts if t >= rel]; first_after.append((min(after) - rel) * 1000 if after else float("inf"))
    else:
        p0 = time.time(); time.sleep(W); p1 = time.time()
    cycles.append({"ref": (r0, r1), "win": (p0, p1), "kind": kind})
stop = True; time.sleep(0.2)
for g in pgids:
    try: os.killpg(g, signal.SIGCONT); os.killpg(g, signal.SIGKILL)
    except Exception: pass
sink.kill()
bq = qstat("vq0"); pq = qstat("vp1", "ip netns exec pod ") if HOLD != "0" else ""
def layers(out):
    """[(kind, handle, sent_pkts, dropped)] for every qdisc layer in a 'tc -s qdisc show' output"""
    return [(m.group(1), m.group(2), int(m.group(3)), int(m.group(4))) for m in
            re.finditer(r"qdisc (\S+) (\S+:)[^\n]*\n\s*Sent \d+ bytes (\d+) pkt \(dropped (\d+)", out)]
# A drop inside a child qdisc is ALSO counted by every parent above it (htb and tbf add the child's drop to their own counter),
# so summing all layers counts one real drop 2 or 3 times. The real loss is the drop count of the queue that holds the data:
LEAF = "30:" if MECH == "tbfgate" else "20:"
Lb = layers(bq); leaf = [x for x in Lb if x[1] == LEAF]
leaf_sent, leaf_drop = (leaf[0][2], leaf[0][3]) if leaf else (0, -1)
leaf_rate = 100.0 * leaf_drop / (leaf_sent + leaf_drop) if leaf and (leaf_sent + leaf_drop) else float("nan")
drops = lambda out: sum(x[3] for x in layers(out)[:1])   # the root/only qdisc of the pod (the plug): one layer, no double count
QLABEL = f"plugfifo_{QBYTES}B" if MECH == "plugleaf" else QUEUE.replace(" ", "_")

res = analyze(pkts, cycles, guard=GUARD); f = lambda q: " / ".join(f"{x:.1f}" for x in q)
med = lambda v: st.median(v) if v else float("nan")
print(f"\nMECH={MECH} HOLD={HOLD} QUEUE='{QLABEL}'{' QBYTES=%d' % QBYTES if MECH == 'plugleaf' else ''} RATE={RATE}Mbit NFLOW={NFLOW} pause={PAUSE_MS}ms cycles={CYCLES}")
print(f"overlapping windows: {res['overlaps']}   (must be 0)")
print(f"bottleneck backlog just before each pause (median): {med(bl)/1000:.0f} kB   (deep queue = large; the data a pod-side hold cannot reach)")
for k in ("pause", "placebo"):
    r = res[k]; print(f"{k:8} n={r['n']:3d}  leak at bottleneck %  min / q1 / median / q3 / max = {f(r['quartiles'])}   aggregate {r['aggregate']:.1f}%")
print("expected: " + {"0": "SIGSTOP only - no known answer, shows the size of the problem",
                      "A": "pod hold only - about 0 for a shallow queue, large for a deep one",
                      "AB": "TRUE leak 0 (pod hold + bottleneck held); anything clearly above 0 is a mechanism failure"}[HOLD])
print("VERDICT:", verdict(res))
print("bottleneck layers (kind handle sent_pkts dropped; parents repeat their children's drops): " + "; ".join(f"{k} {h} {s} {d}" for k, h, s, d in Lb))
print(f"REAL bottleneck loss = leaf {LEAF}: dropped {leaf_drop} of {leaf_sent + leaf_drop} packets ({leaf_rate:.3f}%)   pod plug dropped {drops(pq) if pq else 'n/a'}")
print(f"first packet after release (median ms): {med(first_after):.2f}   toggle time median ms: " +
      ", ".join(f"{k} {med(v)*1000:.2f}" for k, v in tog.items() if v))
print("RESULT mech=%s hold=%s queue=%s rate=%d nflow=%d pause_ms=%d seed=%d pause_agg=%.1f placebo_agg=%.1f pause_med=%.1f backlog_kB=%.0f "
      "leaf_drops=%d leaf_pkts=%d leaf_drop_pct=%.3f drops_a=%s first_after_ms=%.2f overlaps=%d" % (MECH, HOLD, QLABEL, RATE, NFLOW, PAUSE_MS, SEED,
      res['pause']['aggregate'], res['placebo']['aggregate'], res['pause']['quartiles'][2], med(bl) / 1000, leaf_drop, leaf_sent + leaf_drop, leaf_rate,
      drops(pq) if pq else "NA", med(first_after), res['overlaps']))
for c in ("ip netns del pod", "ip netns del peer", "ip link del vq0"): sh(c + " 2>/dev/null", check=False)
