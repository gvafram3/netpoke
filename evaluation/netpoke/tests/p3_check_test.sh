#!/bin/bash
# Known-answer test of control/p3_check.py with synthetic logs in the real Poker/hook/helper formats (poker.c, node_hold.c,
# netpoke_noded.c). Expected: good, stray_prev_arm, stderr_first -> exit 0; extra_hold, failed_nopause, missing_hold, lost_start, stray_unmatched, cut_mid -> exit 1.
#   tests/p3_check_test.sh WORKDIR (must not exist)
# P3 attempt 3: file names in save_pod_logs.sh format, index.tsv with 'created' from p3_mkindex.py (pods 'gkzdp' = the stray pod created
# before the arm start), and every call with --arm-start 2026-12-12T22:40:00Z --known <case>/podlogs.
CHK="$(cd "$(dirname "$0")/../control" && pwd)/p3_check.py"; MKI="$(cd "$(dirname "$0")" && pwd)/p3_mkindex.py"
ATT="--arm-start 2026-12-12T22:40:00Z"
W="${1:?empty work dir}"; [ -e "$W" ] && { echo "$W exists"; exit 1; }; mkdir -p "$W"; cd "$W" || exit 1
python3 - <<'EOF'
import os
def life(t0, n, c):
    P=["FIFO created","nodehold: connected to /run/netpoke/noded.sock"]; H=[f"noded: uptime_s={t0-0.5:.6f} client {c} connected"]
    for i in range(n):
        s=t0+i*0.1
        P+= [f"nodehold: hold n={i+1} took_ns=60000 uptime_s={s+0.00006:.6f}", f"poker: pause_start uptime_s={s:.3f}",
             f"poker: pause_end uptime_s={s+0.02:.3f}", f"nodehold: release took_ns=50000 uptime_s={s+0.0201:.6f}"]
        H+= [f"noded: uptime_s={s+0.00003:.6f} hold client={c} n={i+1} holders=1", f"noded: uptime_s={s+0.00004:.6f} B closed client={c} why=hold took_ns=9000",
             f"noded: uptime_s={s+0.0202:.6f} B open client={c} why=release closed_ms=20.160 took_ns=9000", f"noded: uptime_s={s+0.0203:.6f} release client={c} n={i+1} held_ms=20.17 holders=0"]
    return P,H
def case(name, mut=None):
    d=f"{name}/pods"; os.makedirs(d)
    p1,h1=life(100,5,1); p2,h2=life(200,7,2); p0=["FIFO created","nodehold: connected to /run/netpoke/noded.sock","some app line"]
    H=["noded: uptime_s=50.000000 start dev=x","noded: uptime_s=50.1 ready sock=..."]+h1+h2
    if mut: p0,p1,p2,H=mut(p0,p1,p2,H)
    for i,p in enumerate((p0,p1,p2)): open(f"{d}/20261212T23000{i}Z_pre-redeploy_service2-aaa{i}-b{i}.log","w").write("\n".join(p)+"\n")
    open(f"{name}/helper.log","w").write("\n".join(H)+"\n")
case("good")
case("extra_hold", lambda a,b,c,H:(a,b,c,H+["noded: uptime_s=300.0 hold client=3 n=1 holders=1"]))
case("failed_nopause", lambda a,b,c,H:(a+["nodehold: FAILED connect x at start (No such file); will retry at every pause"],b,c,H))
case("missing_hold", lambda a,b,c,H:(a,b,c,[l for l in H if "uptime_s=200.10003" not in l]))
case("lost_start", lambda a,b,c,H:(a,b[1:],c,H))
# real P3 line order in hold pods: stderr lines merged in front of 'FIFO created' -> still complete (exit 0)
case("stderr_first", lambda a,b,c,H:(a,["netpoke: sch_plug ready on eth0 (limit=100000)","nodehold: connected to /run/netpoke/noded.sock"]+b[:1]+b[2:],c,H))
# start cut after some pauses: 'FIFO created' missing before the first pause -> not verifiable (exit 1)
case("cut_mid", lambda a,b,c,H:(a,b[6:],c,H))
# previous arm's terminating pod filed into this arm's folder (real P3 event, 2026-12-12): excluded only if it is another arm's arm-end log
stray = ["FIFO created"] + [f"poker: pause_{k} uptime_s={10+i*0.1+(0.02 if k == 'end' else 0):.3f}" for i in range(20) for k in ("start", "end")]
for name, armend in (("stray_prev_arm", True), ("stray_unmatched", False)):
    os.makedirs(f"{name}/podlogs/prevarm"); os.makedirs(f"{name}/podlogs/thisarm")
    if armend: open(f"{name}/podlogs/prevarm/20261212T223610Z_arm-end_service2-84d98f9dc5-gkzdp.log", "w").write("\n".join(stray) + "\n")
    open(f"{name}/podlogs/thisarm/20261212T223615Z_pre-redeploy_service2-84d98f9dc5-gkzdp.log", "w").write("\n".join(stray) + "\n")
    p1, h1 = life(100, 5, 1)
    open(f"{name}/podlogs/thisarm/20261212T223911Z_pre-redeploy_service2-674b59fc69-9pjt2.log", "w").write("\n".join(p1) + "\n")
    open(f"{name}/helper.log", "w").write("\n".join(["noded: uptime_s=50.0 ready"] + h1) + "\n")
EOF
for c in */; do python3 "$MKI" "$c" 2026-12-12T23:00:00Z gkzdp 2026-12-12T22:30:00Z; done
pass=0
for c in good:0 extra_hold:1 failed_nopause:1 missing_hold:1 lost_start:1 stray_prev_arm:0 stray_unmatched:1 stderr_first:0 cut_mid:1; do
  n=${c%%:*}; want=${c##*:}; d=$n/pods; [ -d $n/podlogs ] && d=$n/podlogs/thisarm
  python3 "$CHK" $ATT --known $n $n/helper.log $d > $n/out.txt; got=$?
  [ $got = $want ] && { r=PASS; pass=$((pass+1)); } || r=FAIL
  echo "$r $n (exit $got, expected $want): $(tail -1 $n/out.txt)"
done
echo "$pass/9 passed"; grep -h "FOREIGN" */out.txt | sed "s/^/   /"; [ $pass = 9 ] || exit 1
# --holds-slowdown-only (open item 1, fix A): a delay-0 life pauses WITHOUT the hook (baseline / ground truth), delay>0 lives hold.
python3 - <<'PY'
import os
def hooked(t0, n, c, delay):
    P=["FIFO created","nodehold: connected to /run/netpoke/noded.sock",f"SLOWPOKE_DELAY_MICROS={delay}"]; H=[f"noded: uptime_s={t0-0.5:.6f} client {c} connected"]
    for i in range(n):
        s=t0+i*0.1
        P+= [f"nodehold: hold n={i+1} took_ns=60000 uptime_s={s+0.00006:.6f}", f"poker: pause_start uptime_s={s:.3f}",
             f"poker: pause_end uptime_s={s+0.02:.3f}", f"nodehold: release took_ns=50000 uptime_s={s+0.0201:.6f}"]
        H+= [f"noded: uptime_s={s+0.00003:.6f} hold client={c} n={i+1} holders=1", f"noded: uptime_s={s+0.00004:.6f} B closed client={c} why=hold took_ns=9000",
             f"noded: uptime_s={s+0.0202:.6f} B open client={c} why=release closed_ms=20.160 took_ns=9000", f"noded: uptime_s={s+0.0203:.6f} release client={c} n={i+1} held_ms=20.17 holders=0"]
    return P,H
def nohold(t0, n, delayline=True):
    return ["FIFO created"] + (["SLOWPOKE_DELAY_MICROS=0"] if delayline else []) + [f"poker: pause_{k} uptime_s={t0+i*0.1+(0.0003 if k=='end' else 0):.4f}" for i in range(n) for k in ("start","end")]
def case(name, mut=None):
    d=f"{name}/pods"; os.makedirs(d)
    p0=nohold(50, 30); p1,h1=hooked(100,5,1,200); p2,h2=hooked(200,7,2,120)
    H=["noded: uptime_s=40.000000 start dev=x","noded: uptime_s=40.1 ready sock=..."]+h1+h2
    if mut: p0,p1,p2,H=mut(p0,p1,p2,H)
    for i,p in enumerate((p0,p1,p2)): open(f"{d}/20261212T23000{i}Z_pre-redeploy_service2-aaa{i}-b{i}.log","w").write("\n".join(p)+"\n")
    open(f"{name}/helper.log","w").write("\n".join(H)+"\n")
case("so_good")
case("so_hold_in_nohold", lambda a,b,c,H:(a,b,c,H[:2]+["noded: uptime_s=50.5 hold client=9 n=1 holders=1"]+H[2:]))
case("so_nodehold_line_in_nohold", lambda a,b,c,H:(a+["nodehold: connected to /run/netpoke/noded.sock"],b,c,H))
case("so_no_delay_line", lambda a,b,c,H:(nohold(50,30,False),b,c,H))
case("so_missing_hold_in_slowdown", lambda a,b,c,H:(a,b,c,[l for l in H if "uptime_s=200.10003" not in l]))
os.makedirs("oldmode_on_fixA_data"); os.symlink(os.path.abspath("so_good/pods"), "oldmode_on_fixA_data/pods"); os.symlink(os.path.abspath("so_good/helper.log"), "oldmode_on_fixA_data/helper.log")
PY
for c in so_*/; do python3 "$MKI" "$c" 2026-12-12T23:00:00Z; done
p2=0
for c in so_good:0 so_hold_in_nohold:1 so_nodehold_line_in_nohold:1 so_no_delay_line:1 so_missing_hold_in_slowdown:1; do
  n=${c%%:*}; want=${c##*:}
  python3 "$CHK" $ATT --holds-slowdown-only $n/helper.log $n/pods > $n/out.txt; got=$?
  [ $got = $want ] && { r=PASS; p2=$((p2+1)); } || r=FAIL
  echo "$r $n (exit $got, expected $want): $(tail -1 $n/out.txt)"
done
python3 "$CHK" $ATT oldmode_on_fixA_data/helper.log oldmode_on_fixA_data/pods > oldmode_on_fixA_data/out.txt; got=$?
[ $got = 1 ] && { p2=$((p2+1)); r=PASS; } || r=FAIL; echo "$r oldmode_on_fixA_data (exit $got, expected 1: without the flag the no-hold step is not VALID)"
echo "$p2/6 holds-slowdown-only cases passed"; [ $p2 = 6 ]
