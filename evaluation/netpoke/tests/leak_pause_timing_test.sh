#!/bin/bash
# Known-answer test for leak_pause_timing.py: 10 pkt/ms while running; 20 pauses of 20 ms, each with 5 packets in its first 0.5 ms and
# 1 packet at 7 ms. Expected: 5-10 ms bin = 20 packets (1 per pause), 1-2 / 2-5 / 10-20 ms bins = 0, running rate 10.000; the 0-1 ms bin
# holds the 5 planted packets per pause PLUS the generator's own running packet that float rounding puts exactly at pause_start (= 120);
# a wrong clock offset must exit 1.
D=$(mktemp -d); T="$(cd "$(dirname "$0")" && pwd)/leak_pause_timing.py"
python3 - "$D" <<'PY'
import sys; d=sys.argv[1]; off=1797000000.0; up0=1000.0
P=[(up0+0.1+i*0.1, up0+0.1+i*0.1+0.020) for i in range(20)]
open(d+'/mk.txt','w').write(''.join(f"poker: pause_start uptime_s={s:.6f}\npoker: pause_end uptime_s={e:.6f}\n" for s,e in P))
pk=[]; t=up0
while t<up0+2.3:
    if not any(s<=t<e for s,e in P): pk.append(t)
    t+=0.0001
for s,e in P: pk += [s+0.0001*j for j in range(5)] + [s+0.007]
open(d+'/cap.txt','w').write(''.join(f"{t+off:.6f} IP 10.0.0.2.40000 > 10.0.0.3.6784: UDP, length 1000\n" for t in sorted(pk)))
PY
out=$(python3 "$T" "$D/cap.txt" "$D/mk.txt" 1797000000.0 T); echo "$out"; ok=1
echo "$out" | grep -q "running rate 10.000" || ok=0
echo "$out" | grep -Eq "^ +0-1 ms +20.0 +120 " || ok=0
echo "$out" | grep -Eq "^ +1-2 ms +20.0 +0 " || ok=0
echo "$out" | grep -Eq "^ +5-10 ms +100.0 +20 " || ok=0
echo "$out" | grep -Eq "^ +10-20 ms +200.0 +0 " || ok=0
python3 "$T" "$D/cap.txt" "$D/mk.txt" 0 W >/dev/null; [ $? -eq 1 ] || ok=0
[ $ok = 1 ] && echo "leak_pause_timing_test: PASS" || { echo "leak_pause_timing_test: FAIL"; exit 1; }
