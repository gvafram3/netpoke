#!/bin/bash
# Known-answer test of control/p3_check.py with synthetic logs in the real Poker/hook/helper formats (poker.c, node_hold.c,
# netpoke_noded.c). Expected: good -> exit 0; extra_hold, failed_nopause, missing_hold, lost_start -> exit 1.
#   tests/p3_check_test.sh WORKDIR (must not exist)
CHK="$(cd "$(dirname "$0")/../control" && pwd)/p3_check.py"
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
    for i,p in enumerate((p0,p1,p2)): open(f"{d}/{i}_pod.log","w").write("\n".join(p)+"\n")
    open(f"{name}/helper.log","w").write("\n".join(H)+"\n")
case("good")
case("extra_hold", lambda a,b,c,H:(a,b,c,H+["noded: uptime_s=300.0 hold client=3 n=1 holders=1"]))
case("failed_nopause", lambda a,b,c,H:(a+["nodehold: FAILED connect x at start (No such file); will retry at every pause"],b,c,H))
case("missing_hold", lambda a,b,c,H:(a,b,c,[l for l in H if "uptime_s=200.10003" not in l]))
case("lost_start", lambda a,b,c,H:(a,b[1:],c,H))
EOF
pass=0
for c in good:0 extra_hold:1 failed_nopause:1 missing_hold:1 lost_start:1; do
  n=${c%%:*}; want=${c##*:}; python3 "$CHK" $n/helper.log $n/pods > $n/out.txt; got=$?
  [ $got = $want ] && { r=PASS; pass=$((pass+1)); } || r=FAIL
  echo "$r $n (exit $got, expected $want): $(tail -1 $n/out.txt)"
done
echo "$pass/5 passed"; [ $pass = 5 ]
