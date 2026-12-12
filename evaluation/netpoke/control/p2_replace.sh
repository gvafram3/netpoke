#!/bin/bash
# Amendment 3 P2, user's rule (recorded before any P2 result was seen): every P2 point that FAILED to deploy gets ONE replacement run
# right after the last block, same session, same structure, gate open. If a replacement also fails, stop P2.
#   p2_replace.sh ~/results/p2_<time>        (run right after p2_calibrate.sh has finished)
# Replacement rows are appended to points.tsv with block "R". A FAILED point that is NOT a deploy failure is not covered by the rule:
# the script then stops and asks (prints STOP) without running anything. At the end it runs p2_analyze.py on points.tsv.
set -uo pipefail
OUT="${1:?p2 output folder}"; TSV="$OUT/points.tsv"; K="$HOME/kit/control"; R="$HOME/results"
source "$K/ctl_lib.sh"; ensure_hostshell || { echo "host helper pod not ready"; exit 1; }
log(){ echo "$(date -u +%H:%M:%S) $*" | tee -a "$OUT/p2_console.txt"; }
finish(){ "$K/ctl_netcap.sh" off >> "$OUT/p2_console.txt" 2>&1; kubectl delete deployment service1 service2 --ignore-not-found --grace-period=1 >/dev/null 2>&1; }
stop(){ log "STOP: $*"; finish; exit 1; }
mapfile -t FAILED < <(awk -F'\t' 'NR>1 && $5=="FAILED" && $2!="R"{print $2"\t"$3"\t"$4"\t"$6}' "$TSV")
log "replacement step: ${#FAILED[@]} FAILED point(s) in the original schedule"
for f in "${FAILED[@]}"; do
  IFS=$'\t' read -r blk s pt notes <<< "$f"
  echo "$notes" | grep -qiE "deploy failed|loy failed" || stop "block $blk $s $pt us FAILED but not at deploy ($notes): not covered by the replacement rule, ask the user"
done
for f in "${FAILED[@]}"; do
  IFS=$'\t' read -r blk s pt notes <<< "$f"
  [ -f "$R/STOP_FLAG" ] && stop "watchdog STOP_FLAG present: $(tail -1 "$R/STOP_FLAG")"
  c=$s; [ "$s" = U ] && c=10000
  NETCAP_BURST=64000 NETCAP_LEAF=gate "$K/ctl_netcap.sh" "$c" fq_codel > "$OUT/cap_R_${s}_${pt}.txt" 2>&1 || stop "cap $c not set"
  log "replacement for block $blk $s $pt us: $(head -1 "$OUT/cap_R_${s}_${pt}.txt")"
  H "IF=\$(ip -o -4 route show to default | awk '{print \$5}'); tc -s qdisc show dev \$IF; tc -s class show dev \$IF" > "$OUT/tc_R_${s}_${pt}_before.txt" 2>&1
  SECS=20 "$K/quick_tput.sh" yamls-freeze "$pt" > "$OUT/qt_R_${s}_${pt}.txt" 2>&1
  H "IF=\$(ip -o -4 route show to default | awk '{print \$5}'); tc -s qdisc show dev \$IF; tc -s class show dev \$IF" > "$OUT/tc_R_${s}_${pt}_after.txt" 2>&1
  line=$(awk -v p="$pt" '$1==p' "$OUT/qt_R_${s}_${pt}.txt" | head -1)
  rps=$(echo "$line" | awk '{print $2}'); n=$(echo "$line" | sed -E 's/^ *[0-9]+ +[^ ]+ +(req\/s)? *//')
  printf "%s\tR\t%s\t%s\t%s\t%s\n" "$(date -u +%H:%M:%S)" "$s" "$pt" "${rps:-FAILED}" "replaces block $blk; $n" >> "$TSV"
  log "   R $s $pt us: ${rps:-FAILED} req/s $n"
  [[ "${rps:-FAILED}" =~ ^[0-9.]+$ ]] || stop "the replacement for block $blk $s $pt us also FAILED: P2 stopped (user's rule)"
done
finish; log "replacement step done (cap removed, service pods deleted)"
python3 "$K/p2_analyze.py" "$TSV" | tee "$OUT/p2_result_final.txt"
