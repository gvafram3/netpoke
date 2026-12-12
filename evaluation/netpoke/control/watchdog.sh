#!/bin/bash
# Tripwire watchdog. Runs on the control node next to a series and checks every INTERVAL seconds (default 30) for
#   (a) things that make a run physically/operationally invalid  -> HARD: writes ~/results/STOP_FLAG, logs, and (unless WATCHDOG_KILL=0) stops run_series
#   (b) things worth a human look                                  -> SOFT: appended to ~/results/soft_flags.log, never stops anything
# It NEVER judges "does the number look like what we expect": only harness health and impossibilities.
#   watchdog.sh baseline      record the Weave restart counts (do this once per session, after nodes are Ready, BEFORE the series)
#   watchdog.sh run           loop forever (start it in its own screen window: screen -dmS wd ~/kit/control/watchdog.sh run)
#   watchdog.sh once          one pass, print what it finds, exit 0 if no HARD problem (used by the smoke test)
# Series tells us what cap it expects by writing ~/results/.expected_cap ("off" or "<Mbit>"); we compare that with the real tc state every 10th pass.
R="$HOME/results"; mkdir -p "$R"; INTERVAL="${INTERVAL:-30}"; STALL_MIN="${STALL_MIN:-15}"
BASE="$R/weave_baseline.txt"; PODBASE="$R/pod_baseline.txt"; HARD="$R/STOP_FLAG"; SOFT="$R/soft_flags.log"; LOG="$R/watchdog.log"
BOTTLENECK_NODE="${BOTTLENECK_NODE:-worker1}"      # the node that is SUPPOSED to be busy (service A); others busy = soft flag
ts(){ date '+%F %T'; }
say(){ echo "$(ts) $*" | tee -a "$LOG"; }
hard(){ say "HARD: $*"; echo "$(ts) $*" >> "$HARD"; HARDHIT=1; }
soft(){ say "soft: $*"; echo "$(ts) $*" >> "$SOFT"; }
weave_counts(){ kubectl -n kube-system get pods -l name=weave-net --no-headers -o wide 2>/dev/null | awk '{n="?"; for(i=1;i<=NF;i++) if($i ~ /^(control|worker[0-9]+)$/) n=$i; print n"="$4}' | sort; }
# RESTARTS is column 4 (a restart "5 (3h ago)" adds extra columns, so the node name is found by pattern, not by position)
if [ "$1" = baseline ]; then
  weave_counts > "$BASE"; kubectl get pods --no-headers 2>/dev/null | awk '{print $1"="($4+0)}' > "$PODBASE"; rm -f "$HARD"; : > "$R/.expected_cap"; echo off > "$R/.expected_cap"
  echo "weave baseline saved:"; cat "$BASE"; exit 0
fi
[ -s "$BASE" ] || { echo "no weave baseline yet: run  watchdog.sh baseline  first"; exit 2; }
pass=0
check(){
  HARDHIT=0; pass=$((pass+1))
  # 1. nodes Ready
  bad=$(kubectl get nodes --no-headers 2>/dev/null | awk '$2!="Ready"{print $1"("$2")"}' | tr '\n' ' ')
  total=$(kubectl get nodes --no-headers 2>/dev/null | wc -l)
  [ "$total" -ge 4 ] || hard "only $total nodes visible (expected 4)"
  [ -z "$bad" ] || hard "node(s) not Ready: $bad"
  # 2. Weave restart counts unchanged since baseline (a Weave restart mid-run silently changes the network)
  now=$(weave_counts); [ "$now" = "$(cat "$BASE")" ] || hard "Weave restart counts changed: baseline [$(tr '\n' ' ' < "$BASE")] now [$(echo "$now" | tr '\n' ' ')]"
  # 3. experiment pods: restarts or crash loops in the default namespace
  pr=$(kubectl get pods --no-headers 2>/dev/null | awk -v B="$(cat "$PODBASE" 2>/dev/null | tr '\n' ' ')" 'BEGIN{n=split(B,a," ");for(i=1;i<=n;i++){split(a[i],p,"=");b[p[1]]=p[2]}} {r=$4+0; if(($1 in b)? r>b[$1] : r>0 || $3 ~ /CrashLoop|Error|OOMKilled|ImagePull/) print $1":"$3":"$4}' | tr '\n' ' ')
  [ -z "$pr" ] || hard "pod restarts/crash: $pr"
  # 4. control-node disk and memory
  du=$(df / --output=pcent | tail -1 | tr -dc 0-9); [ "${du:-0}" -lt 90 ] || hard "control disk ${du}% full"
  ma=$(awk '/MemAvailable/{a=$2}/MemTotal/{t=$2}END{printf "%d",100*a/t}' /proc/meminfo); [ "${ma:-100}" -gt 5 ] || hard "control memory almost gone (${ma}% available)"
  # 5. CPU / memory of the other nodes (metrics-server), soft only except memory
  kubectl top nodes --no-headers 2>/dev/null | while read -r n c cp m mp; do
    cpn=${cp%\%}; mpn=${mp%\%}
    [ "$n" = "$BOTTLENECK_NODE" ] || { [ "${cpn:-0}" -le 80 ] || soft "$n CPU ${cpn}% (not the bottleneck node, so something else is eating CPU)"; }
    [ "${mpn:-0}" -lt 92 ] || echo "MEMHARD $n ${mpn}%"
  done > "$R/.top.tmp"; grep MEMHARD "$R/.top.tmp" | while read -r _ n p; do hard "node $n memory ${p}"; done
  # 6. wrk errors in the newest log (non-2xx, socket errors), soft
  cur=$(ls -t "$R"/*_rep*.log 2>/dev/null | head -1)
  if [ -n "$cur" ] && pgrep -f run_series.sh >/dev/null; then
    grep -qE "Non-2xx|Socket errors" "$cur" && soft "wrk reports errors in $(basename "$cur") (Non-2xx or socket errors)"
    # 7. stall: newest log not touched for STALL_MIN minutes while a series is running
    age=$(( ( $(date +%s) - $(stat -c %Y "$cur") ) / 60 )); [ "$age" -lt "$STALL_MIN" ] || soft "no log progress for ${age} min in $(basename "$cur") (stalled?)"
  fi
  # 8. cap state: every 10th pass compare tc with what the series expects
  if [ $((pass % 10)) -eq 1 ] && pgrep -f run_series.sh >/dev/null && [ -f "$R/.expected_cap" ]; then
    exp=$(cat "$R/.expected_cap"); real=$("$HOME/kit/control/ctl_netcap.sh" show 2>/dev/null | grep -c "parent 1:10")
    if [ "$exp" = off ] && [ "$real" -gt 0 ]; then soft "a cap is present but the running arm expects none (left over from the previous arm?)"; fi
    if [ "$exp" != off ] && [ "$real" -eq 0 ]; then
      # Re-check before a HARD flag: between two arms run_series.sh removes the cap a second or so before it writes the next arm's .expected_cap
      # (this raised a false HARD at 2026-12-12 11:18:39, one second after n2_freeze_rep5 had finished). Only a cap that is STILL missing 20 s later, with the
      # same expectation, is a real problem.
      sleep 20; exp2=$(cat "$R/.expected_cap" 2>/dev/null); real2=$("$HOME/kit/control/ctl_netcap.sh" show 2>/dev/null | grep -c "parent 1:10")
      if [ "$exp2" = "$exp" ] && [ "$real2" -eq 0 ] && [ "$exp2" != off ] && pgrep -f run_series.sh >/dev/null; then hard "arm expects a ${exp} Mbit cap but none is active on worker2 (confirmed twice, 20 s apart)"; fi
    fi
  fi
  return $HARDHIT
}
stop_series(){
  [ "${WATCHDOG_KILL:-1}" = 1 ] || return
  pgrep -f run_series.sh >/dev/null || return
  say "stopping the series (WATCHDOG_KILL=1): the run in progress is invalid and is kept in the log, flagged, not deleted"
  pkill -f run_series.sh; pkill -f run_arm.sh; "$HOME/kit/control/ctl_netcap.sh" off >/dev/null 2>&1
  [ -n "$NTFY_TOPIC" ] && curl -s -d "NetPoke watchdog: series STOPPED. See ~/results/STOP_FLAG" "https://ntfy.sh/$NTFY_TOPIC" >/dev/null 2>&1
}
case "$1" in
  once) check; rc=$?; [ $rc -eq 0 ] && say "pass OK (no hard problem)" ; exit $rc ;;
  run)  say "watchdog started (every ${INTERVAL}s)"
        while true; do check; [ -f "$HARD" ] && stop_series; sleep "$INTERVAL"; done ;;
  *)    echo "usage: watchdog.sh baseline | run | once"; exit 1 ;;
esac
