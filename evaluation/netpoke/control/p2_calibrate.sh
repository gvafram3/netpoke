#!/bin/bash
# Amendment 3 P2: cap calibration, ground truth only, fq_codel behind the OPEN tbf gate (the P0/P1 structure), plateau rule.
#   p2_calibrate.sh            (run on the control node, in screen or with nohup; ~45-60 min)
# Declared before any P2 data (AMENDMENT3_DRAFT.md):
#   - 2 ground-truth runs per cap per level, mean used; uncapped reference = mean of 3 runs at 760 us and 3 at 400 us, same
#     session, same structure with the gate open; candidates 150, 175, 200 Mbit/s.
#   - one ground-truth run = quick_tput.sh (manual_point.sh MODE=truth: service1 really at the target time, nothing frozen),
#     yamls-freeze, wrk 8 threads, 512 connections, 20 s (as the Stockholm cap calibration).
#   - structure: NETCAP_BURST=64000 NETCAP_LEAF=gate ctl_netcap.sh <C> fq_codel; uncapped = the same command with C = 10000
#     (htb class 1:10 at the parent's 10 Gbit/s, so it never binds; the gate is open and fq_codel is below it).
#   - order (balances slow drift): block 1: U 150 175 200; block 2: 200 175 150 U; block 3: U. Each setting: 760 then 400.
#   - plateau rule: (a) mean(760, cap) >= 0.97 x mean(760, U) and (b) mean(400, cap) <= 0.85 x mean(400, U).
# Stops (cap removed) if a cap cannot be set or ~/results/STOP_FLAG appears. A FAILED point is recorded as FAILED and not retried.
set -uo pipefail
K="$HOME/kit/control"; R="$HOME/results"; OUT="$R/p2_$(date -u +%Y%m%d_%H%M%S)"; mkdir -p "$OUT"
TSV="$OUT/points.tsv"; printf "utc\tblock\tsetting\tlevel_us\treq_s\tnotes\n" > "$TSV"
source "$K/ctl_lib.sh"
log(){ echo "$(date -u +%H:%M:%S) $*" | tee -a "$OUT/p2_console.txt"; }
stop(){ log "STOP: $*"; "$K/ctl_netcap.sh" off >> "$OUT/p2_console.txt" 2>&1; exit 1; }
tcstats(){ H "IF=\$(ip -o -4 route show to default | awk '{print \$5}'); tc -s qdisc show dev \$IF; tc -s class show dev \$IF" > "$1" 2>&1; }
setting(){   # $1 block, $2 setting (U or Mbit/s)
  local blk=$1 s=$2 c=$2; [ "$s" = U ] && c=10000
  [ -f "$R/STOP_FLAG" ] && stop "watchdog STOP_FLAG present: $(tail -1 "$R/STOP_FLAG")"
  NETCAP_BURST=64000 NETCAP_LEAF=gate "$K/ctl_netcap.sh" "$c" fq_codel > "$OUT/cap_b${blk}_${s}.txt" 2>&1 || stop "cap $c not set: $(head -2 "$OUT/cap_b${blk}_${s}.txt" | tr '\n' ' ')"
  log "block $blk setting $s: $(head -1 "$OUT/cap_b${blk}_${s}.txt")"
  tcstats "$OUT/tc_b${blk}_${s}_before.txt"
  SECS=20 "$K/quick_tput.sh" yamls-freeze 760 400 > "$OUT/qt_b${blk}_${s}.txt" 2>&1
  for pt in 760 400; do
    line=$(awk -v p="$pt" '$1==p' "$OUT/qt_b${blk}_${s}.txt" | head -1)
    rps=$(echo "$line" | awk '{print $2}'); notes=$(echo "$line" | cut -c32- | tr '\t' ' ')
    printf "%s\t%s\t%s\t%s\t%s\t%s\n" "$(date -u +%H:%M:%S)" "$blk" "$s" "$pt" "${rps:-FAILED}" "$notes" >> "$TSV"
    log "   $s $pt us: ${rps:-FAILED} req/s $notes"
  done
  grep -o "evidence saved in .*" "$OUT/qt_b${blk}_${s}.txt" >> "$OUT/p2_console.txt"
  tcstats "$OUT/tc_b${blk}_${s}_after.txt"
}
log "P2 start -> $OUT"
for s in U 150 175 200; do setting 1 $s; done
for s in 200 175 150 U; do setting 2 $s; done
setting 3 U
"$K/ctl_netcap.sh" off >> "$OUT/p2_console.txt" 2>&1; log "cap removed"
kubectl delete deployment service1 service2 --ignore-not-found --grace-period=1 >/dev/null 2>&1
python3 - "$TSV" <<'EOF' | tee "$OUT/p2_result.txt"
import sys, csv
rows = list(csv.DictReader(open(sys.argv[1]), delimiter="\t"))
v = {}
bad = []
for r in rows:
    try: v.setdefault((r["setting"], r["level_us"]), []).append(float(r["req_s"]))
    except ValueError: bad.append(r)
need = {"U": 3, "150": 2, "175": 2, "200": 2}
print("P2 RESULT (ground truth, fq_codel behind the open tbf gate, burst 64000; req/s from wrk, 20 s)")
for s in ["U", "150", "175", "200"]:
    for pt in ["760", "400"]:
        x = v.get((s, pt), [])
        print(f"  {s:>4} {pt} us: runs {' '.join('%.1f' % a for a in x) or '-'}  mean {sum(x)/len(x):.1f}" if x else f"  {s:>4} {pt} us: NO VALID RUN",
              "" if len(x) == need[s] else f"  (WARNING: {len(x)} valid runs, declared {need[s]})")
if bad: print("FAILED points:", [(r["setting"], r["level_us"], r["block"]) for r in bad])
m = lambda s, pt: (sum(v[(s, pt)]) / len(v[(s, pt)])) if v.get((s, pt)) else None
U760, U400 = m("U", "760"), m("U", "400")
passing = []
print("\n  CAP   ratio 760 (rule a: >= 0.97)   ratio 400 (rule b: <= 0.85)   verdict")
for s in ["150", "175", "200"]:
    a, b = m(s, "760"), m(s, "400")
    if None in (a, b, U760, U400): print(f"  {s}   incomplete"); continue
    ra, rb = a / U760, b / U400; ok = ra >= 0.97 and rb <= 0.85
    if ok: passing.append(s)
    print(f"  {s}   {ra:.4f} {'pass' if ra >= 0.97 else 'FAIL'}                   {rb:.4f} {'pass' if rb <= 0.85 else 'FAIL'}                   {'PASSES' if ok else 'fails'}")
print("\nCandidates passing both rules:", ", ".join(passing) if passing else "none")
EOF
log "P2 done"
