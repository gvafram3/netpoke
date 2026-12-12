#!/usr/bin/env python3
"""Amendment 3, step P1 unit test: netpoke_noded + Poker hook in the P0 topology (one Linux machine, root, nothing else running).

    sudo python3 noded_test.py      (in a folder holding: netpoke_noded, poker_new, poker_old, check_nodehold.py, leak_est.py, pod_sender.py)

Topology (as P0): netns 'pod' (vp1, Poker's own plug = point A) -> host (vq0: htb 1:10 at 100 Mbit/s, burst 64000 -> LEAF) -> netns 'peer'.
LEAF is built here, as the cap script will build it on the cluster (decision 1):  plug  = 'plug limit QBYTES' left open at handle 10:
                                                                                     tbf   = 'tbf 10gbit burst 64000' at 10: -> fq_codel 30:
Real Poker binaries drive real pauses through their FIFO, exactly as the SlowPoke runtime does.
Tests (one 'TEST <name> PASS|FAIL ...' line each, then a summary):
  T1  hold works: leak at the bottleneck during pauses, hook on (A+B) for every leaf in use, and hook off (A only) as the control.
      Each hook-on run is also checked with check_nodehold.py (must be VALID) and for order: B closed before Poker's SIGSTOP,
      B opened after Poker's SIGCONT.  Leaf parameters before the helper started == after it exited.
  T2  hook off == today's Poker: syscall-by-syscall comparison (strace) of poker_old (the committed Poker) and poker_new with
      SLOWPOKE_NODE_HOLD_SOCK unset, for SLOWPOKE_NETPOKE=0 (freeze arm) and =1 (holdA arm); the helper must see no client.
  T3  safety: auto-release at 2 s; Poker killed mid-hold; helper SIGTERM mid-hold (tbf and plug) restores the leaf; two clients
      (B closed until both release); refusals (second helper, wrong leaf kind); helper absent -> Poker logs FAILED every pause.
"""
import glob, os, re, select, signal, socket, struct, subprocess, sys, threading, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from leak_est import analyze
NODED, PNEW, POLD = (os.path.join(HERE, x) for x in ("netpoke_noded", "poker_new", "poker_old"))
SOCKDIR = "/run/netpoke-test"; SOCK = SOCKDIR + "/noded.sock"; OUT = os.path.join(HERE, "out"); os.makedirs(OUT, exist_ok=True)
FIFO, FIFO_REC = "/tmp/slowpoke_fifo", "/tmp/slowpoke_fifo_recover"
RESULTS = []

def sh(c, check=True):
    r = subprocess.run(c, shell=True, capture_output=True, text=True)
    if check and r.returncode: raise RuntimeError(f"{c}\n{r.stderr.strip()}")
    return r.stdout
def report(name, ok, detail):
    RESULTS.append((name, ok)); print(f"TEST {name} {'PASS' if ok else 'FAIL'}  {detail}", flush=True)
def ping_ok(): return subprocess.run("ping -c 1 -W 0.4 -q 10.1.2.2", shell=True, capture_output=True).returncode == 0
def leaf_line():
    out = sh("tc -d qdisc show dev vq0")
    return next((l.strip() for l in out.splitlines() if re.search(r"qdisc \S+ 10: ", l)), "")
def cleanup_procs():
    # exact process names (-x) / anchored command lines only: a loose -f pattern also matched the ssh command that started this test
    for name in ("poker_new", "poker_old", "netpoke_noded"): subprocess.run(["pkill", "-KILL", "-x", name], capture_output=True)
    cleanup_children(); time.sleep(0.3)

def topo(leaf, qbytes=1514000):
    cleanup_procs()
    for c in ("ip netns del pod", "ip netns del peer", "ip link del vq0", "ip link del vp0"): sh(c + " 2>/dev/null", check=False)
    sh("ip netns add pod; ip netns add peer; ip link add vp0 type veth peer name vp1; ip link set vp1 netns pod;"
       "ip link add vq0 type veth peer name vq1; ip link set vq1 netns peer;"
       "ip addr add 10.1.1.1/24 dev vp0; ip link set vp0 up; ip addr add 10.1.2.1/24 dev vq0; ip link set vq0 up;"
       "ip netns exec pod sh -c 'ip addr add 10.1.1.2/24 dev vp1; ip link set vp1 up; ip link set lo up; ip route add default via 10.1.1.1';"
       "ip netns exec peer sh -c 'ip addr add 10.1.2.2/24 dev vq1; ip link set vq1 up; ip link set lo up; ip route add default via 10.1.2.1';"
       "sysctl -qw net.ipv4.ip_forward=1")
    for dev, ns in (("vp0", ""), ("vq0", ""), ("vp1", "ip netns exec pod "), ("vq1", "ip netns exec peer ")):
        sh(f"{ns}ethtool -K {dev} tso off gso off gro off 2>/dev/null", check=False)
    sh("tc qdisc add dev vq0 root handle 1: htb default 10; tc class add dev vq0 parent 1: classid 1:10 htb rate 100mbit ceil 100mbit burst 64000 cburst 64000")
    if leaf == "plug":
        sh(f"tc qdisc add dev vq0 parent 1:10 handle 10: plug limit {qbytes}; tc qdisc change dev vq0 parent 1:10 handle 10: plug release_indefinite")
    else:
        sh("tc qdisc add dev vq0 parent 1:10 handle 10: tbf rate 10gbit burst 64000 limit 10240; tc qdisc add dev vq0 parent 10:1 handle 30: fq_codel")

def start_helper(mode, tag, extra=()):
    log = f"{OUT}/{tag}.noded.log"
    if os.path.exists(log): os.rename(log, log + f".old{int(time.time())}")
    p = subprocess.Popen([NODED, "--dev", "vq0", "--mode", mode, "--sock", SOCK, "--log", log, *extra])
    for _ in range(50):
        if os.path.exists(log) and "ready" in open(log).read(): break
        if p.poll() is not None: break
        time.sleep(0.05)
    return p, log

def poker_pid(binary):
    out = subprocess.run(["pgrep", "-n", "-x", os.path.basename(binary)], capture_output=True, text=True).stdout.split()
    return int(out[0]) if out else None

def start_poker(binary, tag, hook, netpoke="1", child="sleep 1000", strace=None, pidns=True):
    log = f"{OUT}/{tag}.poker.log"
    env = ["SLOWPOKE_NETPOKE=" + netpoke, "SLOWPOKE_NET_IFACE=vp1"] + (["SLOWPOKE_NODE_HOLD_SOCK=" + hook] if hook else [])
    pre = ["strace", "-qq", "-o", strace] if strace else []      # main thread only: following the child would slow it (see T2)
    # Today's Poker reads the child's process group with getpgid() BEFORE the child has surely called setsid() (race in poker.c
    # main()). Losing the race makes Poker signal its OWN group: on a plain host that stops Poker itself (or this harness).
    # In a container Poker runs as (a child of) PID 1 in group 1, so a lost race sends kill(-1, ...) = every other process in the
    # container = the app. pidns=True reproduces that: Poker is PID 1 and session leader of a new PID namespace (unshare + setsid).
    ns = ["unshare", "--pid", "--fork", "--kill-child", "setsid"] if pidns else []
    p = subprocess.Popen([*ns, "ip", "netns", "exec", "pod", "env", "-u", "SLOWPOKE_NODE_HOLD_SOCK", *env, *pre, binary, "sh", "-c", child],
                         stdout=open(log, "w"), stderr=subprocess.STDOUT, start_new_session=True)
    for _ in range(100):
        if os.path.exists(FIFO) and os.path.exists(FIFO_REC): break
        time.sleep(0.05)
    rec = os.open(FIFO_REC, os.O_RDONLY | os.O_NONBLOCK)
    for _ in range(200):                         # wait (max 10 s) until Poker's monitor thread has opened its end
        try: wr = os.open(FIFO, os.O_WRONLY | os.O_NONBLOCK); break
        except OSError: time.sleep(0.05)
    else: raise RuntimeError(f"Poker did not open {FIFO}; see {log}")
    os.set_blocking(wr, True)
    time.sleep(0.3)
    return p, log, wr, rec

def pause(wr, rec, ns, timeout=10.0):
    """one real Poker pause of ns nanoseconds; returns (t_write, t_recover) in CLOCK_MONOTONIC seconds, or None on timeout"""
    t0 = time.monotonic(); os.write(wr, struct.pack("q", ns))
    r, _, _ = select.select([rec], [], [], timeout)
    if not r: return None
    os.read(rec, 64); return t0, time.monotonic()

def stop_poker(p, wr, rec):
    for fd in (wr, rec):
        try: os.close(fd)
        except OSError: pass
    try: p.send_signal(signal.SIGKILL); p.wait(timeout=5)
    except Exception: pass
    for name in ("poker_new", "poker_old"): subprocess.run(["pkill", "-KILL", "-x", name], capture_output=True)
    cleanup_children()
def cleanup_children():
    for pat in ("^python3 -u " + re.escape(HERE) + "/pod_sender.py constant", "^(sh -c )?sleep 1000$"): subprocess.run(["pkill", "-KILL", "-f", pat], capture_output=True)

def stop_helper(p):
    if p.poll() is None: p.send_signal(signal.SIGTERM)
    try: p.wait(timeout=5)
    except subprocess.TimeoutExpired: p.kill()
    return p.returncode

def grab(log, pat): return [float(x) for x in re.findall(pat, open(log).read())]

# ---------------- T1: the hold works ----------------
def t1(leaf, qbytes, hook, tag, cycles=40, W=0.05, nflow=8):
    topo(leaf, qbytes); before = leaf_line()
    sink = subprocess.Popen(["ip", "netns", "exec", "peer", "python3", "-c",
        "import socket,threading\nl=socket.socket();l.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);l.bind(('10.1.2.2',9300));l.listen(64)\n"
        "def s(c):\n  try:\n    while c.recv(1<<16): pass\n  except OSError: pass\n"
        "while True:\n  c,_=l.accept();threading.Thread(target=s,args=(c,),daemon=True).start()\n"]); time.sleep(0.5)
    pkts = []; stop = [False]
    def sniff():
        s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.bind(("vq0", 0)); s.settimeout(0.05)
        while not stop[0]:
            try: f = s.recv(70000)
            except socket.timeout: continue
            t = time.monotonic()
            if len(f) < 54 or f[12:14] != b"\x08\x00" or f[23] != 6 or f[26:30] != socket.inet_aton("10.1.1.2"): continue
            ihl = (f[14] & 15) * 4; tot = struct.unpack("!H", f[16:18])[0]; doff = (f[14 + ihl + 12] >> 4) * 4
            if tot - ihl - doff > 0: pkts.append((t, True, tot - ihl - doff))
    threading.Thread(target=sniff, daemon=True).start()
    hp, hlog = start_helper("plug" if leaf == "plug" else "tbfgate", tag)
    # today's Poker creates the pod plug (point A) BLOCKED and only opens it at the end of the first pause (a fresh sch_plug starts
    # blocked; net_hold.c does not release it at start-up). As in production, one short first pause opens A; senders start 1 s later.
    senders = "sleep 1; " + " ".join(f"python3 -u {HERE}/pod_sender.py constant {k + 1} 10.1.2.2 9300 &" for k in range(nflow)) + " wait"
    pp, plog, wr, rec = start_poker(PNEW, tag, SOCK if hook else None, child=senders)
    prime = pause(wr, rec, 1_000_000)
    time.sleep(3.5)
    cycles_l, wins = [], []; S = max(0.25, 4 * W)
    for i in range(cycles):
        time.sleep(S); r0 = time.monotonic(); time.sleep(W); r1 = time.monotonic(); time.sleep(0.02)
        if i % 2 == 0:
            w = pause(wr, rec, int(W * 1e9)); time.sleep(0.05)
            if w is None: report(f"T1_{tag}", False, "a pause timed out"); break
            cycles_l.append({"ref": (r0, r1), "win": w, "kind": "pause"}); wins.append(w)
        else:
            p0 = time.monotonic(); time.sleep(W); cycles_l.append({"ref": (r0, r1), "win": (p0, time.monotonic()), "kind": "placebo"})
    time.sleep(0.3); stop[0] = True; stop_poker(pp, wr, rec); sink.kill()
    rc = stop_helper(hp); after = leaf_line()
    res = analyze(pkts, cycles_l, guard=0.003)
    hl = open(hlog).read(); pl = open(plog).read()
    chk = subprocess.run([sys.executable, os.path.join(HERE, "check_nodehold.py"), "--helper-log", hlog, "--poker-log", plog], capture_output=True, text=True)
    closed, opened = grab(hlog, r"uptime_s=([0-9.]+) B closed"), grab(hlog, r"uptime_s=([0-9.]+) B open")
    held, rel = grab(plog, r"nodehold: hold n=\d+ took_ns=\d+ uptime_s=([0-9.]+)"), grab(plog, r"nodehold: release took_ns=\d+ uptime_s=([0-9.]+)")
    ends = grab(plog, r"poker: pause_end uptime_s=([0-9.]+)")
    tog = sorted(int(x) for x in re.findall(r"B (?:closed|open) client=\d+ why=\w+(?: closed_ms=[0-9.]+)? took_ns=(\d+)", hl))
    rtt = sorted(int(x) for x in re.findall(r"nodehold: (?:hold n=\d+|release) took_ns=(\d+)", pl))
    med = lambda v: v[len(v) // 2] if v else float("nan")
    npause = len(wins)
    line = (f"leaf={leaf}{'' if leaf != 'plug' else '_' + str(qbytes) + 'B'} hook={'on' if hook else 'off'} pauses={npause}+1 priming "
            f"pause_leak_agg={res['pause']['aggregate']:.1f}% placebo_agg={res['placebo']['aggregate']:.1f}% overlaps={res['overlaps']} pkts={len(pkts)}")
    if hook:
        n = min(len(closed), len(held)); m = min(len(opened), len(rel))
        bad_close = sum(1 for i in range(n) if closed[i] > held[i])                 # B closed after Poker got its answer -> SIGSTOP could precede B
        bad_open = sum(1 for i in range(m) if opened[i] < rel[i])                   # B opened before Poker asked (i.e. before SIGCONT)
        bad_end = sum(1 for i in range(min(len(opened), len(ends))) if opened[i] < ends[i] - 0.0005)   # pause_end has 1 ms resolution
        late = max((closed[i + 1] - wins[i][0]) * 1000 for i in range(min(len(closed) - 1, npause))) if len(closed) > 1 and npause else float("nan")
        ok = (prime is not None and res['pause']['aggregate'] <= 2.0 and chk.returncode == 0 and len(closed) == npause + 1 == len(opened) == len(held) == len(rel)
              and bad_close == bad_open == bad_end == 0 and before == after and rc == 0 and res['overlaps'] == 0)
        report(f"T1_{tag}", ok, line + f" | check_nodehold: {chk.stdout.strip().splitlines()[-1]} | B closed/opened {len(closed)}/{len(opened)}, Poker holds/releases "
               f"{len(held)}/{len(rel)} | order violations close={bad_close} open={bad_open} vs_pause_end={bad_end} | B closed at most {late:.2f} ms after the pause "
               f"request (leak window starts 3 ms after it) | helper toggle median {med(tog)/1000:.0f} us, Poker round trip median {med(rtt)/1000:.0f} us | "
               f"leaf restored identical: {before == after} | helper exit rc={rc}")
        print("   check_nodehold:", chk.stdout.strip().replace("\n", " | "))
    else:
        ok = "client" not in hl and "nodehold" not in pl and res['overlaps'] == 0 and before == after
        report(f"T1_{tag}", ok, line + f" | helper saw a client: {'client' in hl} | Poker printed nodehold lines: {'nodehold' in pl} (control: A only)")
    return res['pause']['aggregate']

# ---------------- T2: hook off == today ----------------
def syscalls(f):
    out = []
    for l in open(f):
        m = re.match(r"(\w+)\(", l)
        if m and (not out or out[-1] != m.group(1)): out.append(m.group(1))
    return out
def t2(netpoke):
    """Two runs per binary. Start-up: strace of Poker's main thread only (no -f: tracing the child would slow it and can make
    today's Poker lose its getpgid() race). Pauses: strace -ff attached to the RUNNING Poker (all its threads, not the child)."""
    seqs = {}
    for b in (POLD, PNEW):
        name = os.path.basename(b); tag = f"t2_{name}_np{netpoke}"
        st_main = f"{OUT}/{tag}.start.st"
        pp, plog, wr, rec = start_poker(b, tag + "_start", None, netpoke=netpoke, strace=st_main, pidns=False)
        time.sleep(1.0); stop_poker(pp, wr, rec); time.sleep(0.3)     # start-up only (no pause: the getpgid race does not matter here)
        mainseq = syscalls(st_main); cut = [i for i, x in enumerate(mainseq) if x in ("clone3", "clone")]
        start = mainseq[:cut[-1] + 1] if cut else mainseq           # up to the creation of the last thread; then it blocks in join
        pre = f"{OUT}/{tag}.pause.st"
        pp, plog, wr, rec = start_poker(b, tag, None, netpoke=netpoke)
        tr = subprocess.Popen(["strace", "-ff", "-qq", "-p", str(poker_pid(b)), "-o", pre], stderr=subprocess.DEVNULL); time.sleep(1.0)
        done = 0
        for _ in range(15):
            if pause(wr, rec, 20_000_000) is None: break
            done += 1; time.sleep(0.05)
        time.sleep(0.2); stop_poker(pp, wr, rec)
        try: tr.wait(timeout=5)
        except subprocess.TimeoutExpired: tr.kill()
        segs = []
        for f in glob.glob(pre + ".*"):
            if not re.search(r'^read\(\d+, .*= 8$', open(f).read(), re.M): continue
            cur = None
            for l in open(f):
                m = re.match(r"(\w+)\(", l)
                if not m: continue
                if re.match(r'^read\(\d+, .*= 8$', l.strip()):
                    if cur: segs.append(tuple(cur))
                    cur = []
                if cur is not None and (not cur or cur[-1] != m.group(1)): cur.append(m.group(1))
            if cur: segs.append(tuple(cur))
        alltxt = open(st_main).read() + "".join(open(f).read() for f in glob.glob(pre + ".*"))
        # if_nametoindex() in today's net_hold.c opens an AF_UNIX DGRAM socket, so look for what the hook would do: connect to a path
        seqs[b] = (start, sorted(set(segs[:-1])), len(segs), open(plog).read(), done,
                   bool(re.search(r"connect\(\d+, \{sa_family=AF_UNIX", alltxt)) or "noded" in alltxt)
    o, n = seqs[POLD], seqs[PNEW]
    same_main, same_pause = o[0] == n[0], o[1] == n[1]
    detail = (f"SLOWPOKE_NETPOKE={netpoke} hook unset | start-up syscall sequence identical: {same_main} ({len(o[0])} vs {len(n[0])} calls) | "
              f"per-pause syscall sequences identical: {same_pause} (pauses done {o[4]} vs {n[4]}, traced {o[2]} vs {n[2]}; distinct sequences "
              f"{len(o[1])} vs {len(n[1])}) | new Poker connected to a unix socket path: {n[5]}")
    if not same_main:
        import difflib; print("   start-up diff:", list(difflib.unified_diff(o[0], n[0], lineterm="", n=1))[:40])
    if not same_pause: print("   old:", o[1], "\n   new:", n[1])
    report(f"T2_hookoff_netpoke{netpoke}", same_main and same_pause and o[4] == n[4] == 15 and o[2] >= 14 and n[2] >= 14
           and "nodehold" not in n[3] and not n[5], detail)
    for sq in o[1]: print("   per-pause sequence (old):", " ".join(sq))
    for sq in n[1]: print("   per-pause sequence (new):", " ".join(sq))

# ---------------- T3: safety ----------------
def bg_pause(wr, rec, ns):
    box = {}; th = threading.Thread(target=lambda: box.setdefault("r", pause(wr, rec, ns, timeout=ns / 1e9 + 5))); th.start(); return th, box

def t3_auto():
    topo("plug"); hp, hlog = start_helper("plug", "t3_auto"); pp, plog, wr, rec = start_poker(PNEW, "t3_auto", SOCK)
    th, box = bg_pause(wr, rec, 3_000_000_000); time.sleep(0.5); closed_ok = not ping_ok()
    time.sleep(1.9); open_ok = ping_ok(); th.join(); time.sleep(0.2)
    stop_poker(pp, wr, rec); stop_helper(hp)
    hl, pl = open(hlog).read(), open(plog).read(); held = grab(hlog, r"auto-release client=\d+ held_ms=([0-9.]+)")
    chk = subprocess.run([sys.executable, os.path.join(HERE, "check_nodehold.py"), "--helper-log", hlog, "--poker-log", plog], capture_output=True, text=True)
    ok = closed_ok and open_ok and len(held) == 1 and 1990 <= held[0] <= 2100 and "FAILED release answer=X" in pl and chk.returncode == 1
    report("T3_auto_release", ok, f"B closed at 0.5 s: {closed_ok} | auto-release after {held} ms | B open at 2.4 s (pause still running): {open_ok} | "
           f"Poker logged FAILED release: {'FAILED release answer=X' in pl} | check_nodehold says: {chk.stdout.strip().splitlines()[-1]}")

def t3_poker_killed():
    topo("plug"); hp, hlog = start_helper("plug", "t3_kill"); pp, plog, wr, rec = start_poker(PNEW, "t3_kill", SOCK)
    th, box = bg_pause(wr, rec, 1_500_000_000); time.sleep(0.4); closed_ok = not ping_ok()
    os.kill(poker_pid(PNEW), signal.SIGKILL); time.sleep(0.2); open_ok = ping_ok()
    stop_poker(pp, wr, rec); th.join(); stop_helper(hp); hl = open(hlog).read()
    report("T3_poker_killed_mid_hold", closed_ok and open_ok and "disconnect-release" in hl,
           f"B closed during pause: {closed_ok} | Poker SIGKILLed -> helper logged disconnect-release: {'disconnect-release' in hl} | B open 0.2 s later: {open_ok}")

def t3_helper_term(leaf):
    topo(leaf); before = leaf_line(); hp, hlog = start_helper("plug" if leaf == "plug" else "tbfgate", f"t3_term_{leaf}")
    pp, plog, wr, rec = start_poker(PNEW, f"t3_term_{leaf}", SOCK)
    th, box = bg_pause(wr, rec, 1_500_000_000); time.sleep(0.4)
    during = leaf_line(); closed_ok = (not ping_ok()) if leaf == "plug" else ("8Kbit" in during)
    rc = stop_helper(hp); time.sleep(0.1); after = leaf_line(); open_ok = ping_ok()
    th.join(); time.sleep(0.2); stop_poker(pp, wr, rec); pl = open(plog).read(); hl = open(hlog).read()
    ok = closed_ok and open_ok and before == after and rc == 0 and "restore_open=OK" in hl and "FAILED release" in pl
    report(f"T3_helper_SIGTERM_mid_hold_{leaf}", ok, f"B closed during pause: {closed_ok}{' (leaf showed: ' + during + ')' if leaf != 'plug' else ''} | helper exit rc={rc}, "
           f"restore_open=OK: {'restore_open=OK' in hl} | leaf identical to before the helper started: {before == after} | traffic passes: {open_ok} | "
           f"Poker's later release logged FAILED: {'FAILED release' in pl}")

def t3_two_clients():
    topo("plug"); hp, hlog = start_helper("plug", "t3_two")
    def cli():
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(SOCK); s.settimeout(1); return s
    def ask(s, m): s.send(m); return s.recv(1)
    a, b = cli(), cli(); steps = []
    steps.append(("A hold", ask(a, b"H"), not ping_ok()))
    steps.append(("B hold", ask(b, b"H"), not ping_ok()))
    steps.append(("A release", ask(a, b"R"), not ping_ok()))            # B still holds -> must stay closed
    steps.append(("B release", ask(b, b"R"), ping_ok()))                # nobody holds -> open
    a.close(); b.close(); stop_helper(hp)
    ok = all(r == b"K" and c for _, r, c in steps)
    report("T3_two_clients", ok, " | ".join(f"{n}: answer {r.decode()} {'closed' if i < 3 else 'open'} as expected={c}" for i, (n, r, c) in enumerate(steps)))

def t3_refusals():
    topo("plug"); before = leaf_line(); hp, _ = start_helper("plug", "t3_ref_first")
    r2 = subprocess.run([NODED, "--dev", "vq0", "--mode", "plug", "--sock", SOCK], capture_output=True, text=True)
    stop_helper(hp)
    r3 = subprocess.run([NODED, "--dev", "vq0", "--mode", "tbfgate", "--sock", SOCK], capture_output=True, text=True)
    topo("tbf"); before_t = leaf_line()
    r4 = subprocess.run([NODED, "--dev", "vq0", "--mode", "plug", "--sock", SOCK], capture_output=True, text=True)
    sh("tc qdisc del dev vq0 parent 1:10 handle 10: 2>/dev/null", check=False)
    r5 = subprocess.run([NODED, "--dev", "vq0", "--mode", "plug", "--sock", SOCK], capture_output=True, text=True)
    ok = r2.returncode == 1 and "already serving" in r2.stderr and r3.returncode == 1 and "mode needs 'tbf'" in r3.stderr and r4.returncode == 1 \
         and "mode needs 'plug'" in r4.stderr and r5.returncode == 1 and ("found 0 qdiscs" in r5.stderr or "mode needs 'plug'" in r5.stderr)
    report("T3_refusals", ok, f"second helper rc={r2.returncode} | tbfgate on a plug leaf rc={r3.returncode} | plug on a tbf leaf rc={r4.returncode} | "
           f"no leaf rc={r5.returncode} | messages: {[re.sub(r'^noded: uptime_s=[0-9.]+ ', '', x.stderr.strip()) for x in (r2, r3, r4, r5)]}")

def t3_helper_absent():
    topo("plug"); pp, plog, wr, rec = start_poker(PNEW, "t3_absent", SOCK + ".none"); got = 0
    for _ in range(5):
        if pause(wr, rec, 20_000_000) is not None: got += 1
        time.sleep(0.05)
    time.sleep(0.2); stop_poker(pp, wr, rec); pl = open(plog).read()
    nf = pl.count("nodehold: FAILED hold")
    report("T3_helper_absent", got == 5 and nf == 5 and "FAILED connect" in pl,
           f"pauses completed {got}/5 (A only) | 'FAILED connect' at start: {'FAILED connect' in pl} | 'FAILED hold' lines: {nf}")

if os.geteuid() != 0: sys.exit("run as root")
print("kernel", os.uname().release, flush=True)
for tag, leaf, qb in (("plug_1514000B", "plug", 1514000), ("plug_30280B", "plug", 30280), ("tbf_fq_codel", "tbf", 0)):
    t1(leaf, qb, True, "on_" + tag)
for tag, leaf, qb in (("plug_1514000B", "plug", 1514000), ("tbf_fq_codel", "tbf", 0)):
    t1(leaf, qb, False, "off_" + tag)
topo("plug")
hp, hlog = start_helper("plug", "t2_helper")
for np_ in ("0", "1"): t2(np_)
stop_helper(hp); report("T2_helper_saw_no_client", "client" not in open(hlog).read(), "helper running during both hook-off Poker runs; client connections seen: " + str("client" in open(hlog).read()))
t3_auto(); t3_poker_killed(); t3_helper_term("tbf"); t3_helper_term("plug"); t3_two_clients(); t3_refusals(); t3_helper_absent()
cleanup_procs()
for c in ("ip netns del pod", "ip netns del peer", "ip link del vq0", "ip link del vp0"): sh(c + " 2>/dev/null", check=False)
print(f"SUMMARY {sum(ok for _, ok in RESULTS)}/{len(RESULTS)} tests passed" + ("" if all(ok for _, ok in RESULTS) else ": FAILED " + ", ".join(n for n, ok in RESULTS if not ok)))
