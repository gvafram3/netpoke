#!/bin/bash
# Amendment 3 open item 2: PRIORITY SIDE TEST part 2 = cluster dry check (declared in AMENDMENT3_DRAFT.md 2026-12-13 before it runs).
#   prio_cluster.sh OUTDIR [settings...]      default order: none fifo50 nice-20 nice-20 fifo50 none
# Each session = p3_leak_selftest.sh (cap 175 burst 64000, fq_codel gate leaf, helper tbfgate under NODED_PRIO, one holdAB capture
# session 20 s at 400 us, helper stop, p3_check, cap off). Per session extra_hold.py on the helper log and the session's pod log.
# Prints per session and pooled per setting: extra % of pause time and ms per pause, failures; then the declared decision.
OUT="${1:?out dir}"; shift; ORDER="${*:-none fifo50 nice-20 nice-20 fifo50 none}"; mkdir -p "$OUT"; K="$HOME/kit/control"
EH="$HOME/kit/analysis/extra_hold.py"; C="$OUT/console.txt"; log(){ echo "[prio $(date -u +%T)] $*" | tee -a "$C"; }
declare -A N SP SX F
k=0
for p in $ORDER; do
  k=$((k+1)); D="$OUT/${k}_$p"
  [ -f "$HOME/results/STOP_FLAG" ] && { log "STOP_FLAG present; stopping"; exit 1; }
  NODED_PRIO=$p "$K/p3_leak_selftest.sh" "$D" > "$D.out" 2>&1; rc=$?
  pr=$(grep -h priority "$D/helper_start.txt" | sed 's/^ *//'); hs=$(tr '\n' ' ' < "$D/helper_stop.txt")
  hb=$(echo "$hs" | grep -o 'auto_releases=[0-9]* disconnect_releases=[0-9]* fails=[0-9]*')
  bad=$(echo "$hb" | grep -o '[0-9]*' | paste -sd+ | bc); [ -n "$bad" ] || bad=1
  grep -q 'p3_check exit=0' "$D/selftest_console.txt" || bad=$((bad+1)); [ $rc -eq 0 ] || bad=$((bad+1))
  mkdir -p "$D/empty"; e=$(python3 "$EH" "$D/helper.log" "$D/empty" $(ls "$D"/leak/podlog/*_leak_service2-*.log) | tail -1)
  read -r n sp sc sd <<< "$(echo "$e" | awk '{print $(NF-4), $(NF-3), $(NF-2), $(NF-1)}')"
  N[$p]=$(( ${N[$p]:-0} + n )); SP[$p]=$(echo "${SP[$p]:-0} + $sp" | bc -l); SX[$p]=$(echo "${SX[$p]:-0} + $sc + $sd" | bc -l); F[$p]=$(( ${F[$p]:-0} + bad ))
  log "session $k $p: selftest exit $rc | $pr | $hb | pauses $n, close $sc ms, hold-pause $sd ms, pause $sp ms -> extra $(echo "scale=2; 100*($sc+$sd)/$sp" | bc -l)% ($(echo "scale=3; ($sc+$sd)/$n" | bc -l) ms/pause) | failures $bad | B leak: $(grep -o 'B bottleneck: [^|]*' "$D/leak/leak_result.txt")"
done
best=""; bestv=""
for p in $(echo $ORDER | tr ' ' '\n' | sort -u); do
  v=$(echo "scale=4; 100*${SX[$p]}/${SP[$p]}" | bc -l)
  log "POOLED $p: ${N[$p]} pauses, extra $(printf %.2f $v)% of pause time, $(echo "scale=3; ${SX[$p]}/${N[$p]}" | bc -l) ms/pause, failures ${F[$p]}"
  eval "V_${p//-/_}=$v"
  if [ "$p" != none ] && [ "${F[$p]}" = 0 ] && { [ -z "$bestv" ] || [ "$(echo "$v < $bestv" | bc -l)" = 1 ]; }; then best=$p; bestv=$v; fi
done
vn=$(echo "scale=4; 100*${SX[none]}/${SP[none]}" | bc -l)
if [ -n "$best" ] && [ "$(echo "$bestv < $vn" | bc -l)" = 1 ]; then log "DECISION (declared rule, cluster part; spare-machine failures must also be 0): ADOPT $best (pooled $(printf %.2f $bestv)% < none $(printf %.2f $vn)%)"
else log "DECISION (declared rule): NO PRIORITY (no zero-failure candidate below none's pooled $(printf %.2f $vn)%)"; fi
