#!/bin/bash
# Amendment 3 P3 cluster pilot (outside the record): 11 arms, each ONCE, levels 400/560/760 us, cap 175 Mbit/s burst 64000.
#   p3_run_series.sh OUTDIR          start inside screen on the control node (start: see the P3 record in AMENDMENT3_DRAFT.md)
# The file name contains "run_series.sh" on purpose: the watchdog's cap check and its hard-flag stop (pkill -f run_series.sh) look
# for that string, so they cover this driver exactly as they covered the Amendment 2 series.
# Per arm (order shuffled once, printed):
#   STOP_FLAG check -> .expected_cap -> cap + leaf (ctl_netcap.sh, NETCAP_LEAF gate|plug; no-cap arms: the same gate structure with the
#   htb class at 10000 Mbit/s, as P2's uncapped reference) -> holdAB: start netpoke_noded (tbfgate for gate leaves, plug for plug
#   leaves) -> run_arm.sh (NUM_REQ 60000, SLOWPOKE_LEVELS=400,560,760, NUM_EXP=3) -> holdAB and the declared holdA controls:
#   p3_leak.sh capture session at 400 us -> tc counters -> holdAB: stop the helper (restore_open must be OK), fetch its log, run
#   p3_check.py over every pod life of the arm and of the capture session -> cap off -> the run_series validity checks.
# P3 attempt 3: no service1/service2 pod may exist when an arm starts, after run_arm.sh, or after a capture session (wait_pods_gone.sh,
# 120 s, else stop); every checker attributes pod lives by creation time against this arm's start (p3_podlives.py: --arm-start, and
# --known folders where earlier sessions' arm-end / capture logs are saved).
# Any failure stops the pilot (the helper is stopped and the cap removed first). dmesg 'too many events' is counted on worker2
# before and after every arm. Results: OUTDIR/<label>/ plus the run log ~/results/<label>_rep1.log and pod logs in ~/results/podlogs.
OUT="${1:?out dir}"; mkdir -p "$OUT"; K="$HOME/kit/control"; R="$HOME/results"
log(){ echo "[p3 $(date -u +%T)] $*" | tee -a "$OUT/p3_console.txt"; }
# label | yamls | cap | queue words | NETCAP_LEAF | NETCAP_PLUG_BYTES | helper mode (empty = no helper) | capture session (1/0)
ARMS="p3_fqc_freeze|yamls-freeze_p3|175|fq_codel|gate|||0
p3_fqc_holdA|yamls-hold_p3|175|fq_codel|gate|||1
p3_fqc_holdAB|yamls-hold2_p3|175|fq_codel|gate||tbfgate|1
p3_pf1000_freeze|yamls-freeze_p3|175||plug|1514000||0
p3_pf1000_holdA|yamls-hold_p3|175||plug|1514000||1
p3_pf1000_holdAB|yamls-hold2_p3|175||plug|1514000|plug|1
p3_pf20_freeze|yamls-freeze_p3|175||plug|30280||0
p3_pf20_holdA|yamls-hold_p3|175||plug|30280||0
p3_pf20_holdAB|yamls-hold2_p3|175||plug|30280|plug|1
p3_nocap_freeze|yamls-freeze_p3|10000|fq_codel|gate|||0
p3_nocap_holdAB|yamls-hold2_p3|10000|fq_codel|gate||tbfgate|1"
events(){ source "$K/ctl_lib.sh"; ensure_hostshell >/dev/null 2>&1; H "dmesg | grep -c 'too many events'" 2>/dev/null | tail -1; }
HELPER_UP=""
fail(){ log "STOP: $*"; [ -n "$HELPER_UP" ] && "$K/ctl_noded.sh" stop "$HELPER_UP" >> "$OUT/p3_console.txt" 2>&1
        "$K/ctl_netcap.sh" off >> "$OUT/p3_console.txt" 2>&1; echo off > "$R/.expected_cap"; log "pilot STOPPED (helper stopped, cap removed)"; exit 1; }
# P3_ORDER="label label ..." = a declared arm order (must be exactly the 11 labels); unset = shuffled here (attempt 1 behaviour).
if [ -n "${P3_ORDER:-}" ]; then
    want=$(echo "$ARMS" | cut -d'|' -f1 | sort | tr '\n' ' '); got=$(echo $P3_ORDER | tr ' ' '\n' | sort | tr '\n' ' ')
    [ "$want" = "$got" ] || { log "P3_ORDER is not exactly the 11 arms: $P3_ORDER"; exit 1; }
    ORDER=$(for l in $P3_ORDER; do echo "$ARMS" | grep "^$l|"; done)
else ORDER=$(echo "$ARMS" | shuf); fi
# P3_HOLDS_SLOWDOWN_ONLY=1 (open item 1, fix A): every arm's baseline and ground-truth steps deploy yamls-freeze_p3 (no holds, pauses
# kept) via run_arm.sh NOHOLD_YDIR; after every arm p3_stepcheck.py must pass, and p3_check.py runs with --holds-slowdown-only.
FIXA="${P3_HOLDS_SLOWDOWN_ONLY:-0}"; NOHOLD=""; CHKFLAG=""; [ "$FIXA" = 1 ] && { NOHOLD=yamls-freeze_p3; CHKFLAG=--holds-slowdown-only; }
log "P3 pilot start; fix A (holds in slowdown steps only): $FIXA; helper priority: ${NODED_PRIO:-none}; arm order: $(echo "$ORDER" | cut -d'|' -f1 | tr '\n' ' ')"
export NUM_REQ=60000 NUM_EXP=3 SLOWPOKE_LEVELS=400,560,760
while IFS='|' read -r label y cap queue leaf plugb hmode cap_s; do
  [ -f "$R/STOP_FLAG" ] && { log "STOP_FLAG present before $label:"; cat "$R/STOP_FLAG" | tee -a "$OUT/p3_console.txt"; fail "STOP_FLAG"; }
  [ -s "$R/${label}_rep1.log" ] && fail "$R/${label}_rep1.log exists (move it aside first)"
  [ -e "$R/podlogs/${label}_rep1" ] && fail "$R/podlogs/${label}_rep1 exists (move it aside first)"
  A="$OUT/$label"; mkdir -p "$A"
  "$K/wait_pods_gone.sh" 120 "before $label" > "$A/pods_gone_before.txt" 2>&1 < /dev/null || fail "$label: $(tail -1 "$A/pods_gone_before.txt")"
  ARM_START=$(date -u +%Y-%m-%dT%H:%M:%SZ); echo "$ARM_START" > "$A/arm_start.txt"
  ATT="--arm-start $ARM_START --known $R/podlogs --known $OUT"
  log "$label: arm start $ARM_START ($(tail -1 "$A/pods_gone_before.txt"))"; ev0=$(events)
  echo "$cap" > "$R/.expected_cap"
  NETCAP_BURST=64000 NETCAP_LEAF="$leaf" NETCAP_PLUG_BYTES="$plugb" "$K/ctl_netcap.sh" "$cap" $queue > "$A/cap.txt" 2>&1 < /dev/null || fail "$label: cap not set: $(tr '\n' ' ' < "$A/cap.txt" | cut -c1-200)"
  log "$label: $(head -1 "$A/cap.txt")"
  if [ -n "$hmode" ]; then
    "$K/ctl_noded.sh" start "$hmode" "$label.log" > "$A/helper_start.txt" 2>&1 < /dev/null || { cat "$A/helper_start.txt" >> "$OUT/p3_console.txt"; fail "$label: helper did not start"; }
    HELPER_UP="$label.log"; log "$label: helper up ($hmode) $(grep -h 'priority (' "$A/helper_start.txt" | sed 's/^ *//')"
    # NODED_PRIO read-back must match the declared setting (attempt 2: fifo50 -> SCHED_FIFO priority 50)
    case "${NODED_PRIO:-none}" in
      fifo50)  grep -q "SCHED_FIFO" "$A/helper_start.txt" && grep -q "scheduling priority: 50" "$A/helper_start.txt" ;;
      nice-20) grep -q "nice=-20" "$A/helper_start.txt" ;;
      *)       grep -q "SCHED_OTHER" "$A/helper_start.txt" && grep -q "nice=0" "$A/helper_start.txt" ;;
    esac || fail "$label: helper priority read-back does not match NODED_PRIO=${NODED_PRIO:-none}"
  fi
  NOHOLD_YDIR="$NOHOLD" "$K/run_arm.sh" "$label" "$y" 1 < /dev/null > "$A/run_arm.txt" 2>&1; log "$label: run_arm: $(tail -1 "$A/run_arm.txt")"
  "$K/wait_pods_gone.sh" 120 "after run_arm $label" > "$A/pods_gone_after_arm.txt" 2>&1 < /dev/null || fail "$label: $(tail -1 "$A/pods_gone_after_arm.txt")"
  log "$label: $(tail -1 "$A/pods_gone_after_arm.txt")"
  if [ "$cap_s" = 1 ]; then
    "$K/p3_leak.sh" "$label" "$y" "$A/leak" < /dev/null > "$A/leak_console.txt" 2>&1; lrc=$?
    log "$label: capture session exit=$lrc: $(grep '^SUMMARY' "$A/leak/leak_result.txt" | tail -1)"
    "$K/wait_pods_gone.sh" 120 "after the capture session $label" > "$A/pods_gone_after_capture.txt" 2>&1 < /dev/null || fail "$label: $(tail -1 "$A/pods_gone_after_capture.txt")"
    log "$label: $(tail -1 "$A/pods_gone_after_capture.txt")"
  fi
  "$K/ctl_netcap.sh" show > "$R/${label}_rep1.tc.txt" 2>&1 < /dev/null; cp "$R/${label}_rep1.tc.txt" "$A/tc.txt"
  if [ -n "$hmode" ]; then
    "$K/ctl_noded.sh" stop "$label.log" > "$A/helper_stop.txt" 2>&1 < /dev/null; src=$?; HELPER_UP=""
    "$K/ctl_noded.sh" fetch "$label.log" > "$A/helper.log" 2>&1 < /dev/null
    log "$label: helper stopped: $(tr '\n' ' ' < "$A/helper_stop.txt" | cut -c1-220)"
    extra=$(ls "$A"/leak/podlog/*_leak_service2-*.log 2>/dev/null)
    python3 "$K/p3_check.py" $ATT $CHKFLAG "$A/helper.log" "$R/podlogs/${label}_rep1" $extra > "$A/nodehold_check.txt" 2>&1; crc=$?
    log "$label: $(tail -1 "$A/nodehold_check.txt")"
    # REPORT-ONLY: close time p50/p99 (ms) per pod life with holds, from check_nodehold's report lines
    log "$label: close time p50/p99 ms per pod life (report-only): $(grep -o 'close_time_ms: n=[0-9]* p50=[0-9.]* p99=[0-9.]*' "$A/nodehold_check.txt" | sed 's/close_time_ms: //' | paste -sd ';')"
    # REPORT-ONLY (user request 2026-12-13): extra point-B hold time per step, % of pause time (close + hold longer than pause)
    python3 "$HOME/kit/analysis/extra_hold.py" $ATT "$A/helper.log" "$R/podlogs/${label}_rep1" $extra > "$A/extra_hold.txt" 2>&1 || true
    log "$label: extra hold (report-only): $(awk '/^ *(baseline|GT|slowdown|capture|extra)/ && $(NF-4)+0>0 {printf "%s %s %s; ", $1, $2, $NF}' "$A/extra_hold.txt")"
    [ $src -eq 0 ] || fail "$label: helper did not exit cleanly with restore_open=OK"
  fi
  "$K/ctl_netcap.sh" off > /dev/null 2>&1 < /dev/null; echo off > "$R/.expected_cap"
  ev1=$(events); log "$label: 'too many events' lines in worker2 dmesg: before ${ev0:-?} after ${ev1:-?}"
  L="$R/${label}_rep1.log"
  if [ "$FIXA" = 1 ]; then
    akind=${label##*_}; akind=${akind/holdab/holdAB}
    python3 "$K/p3_stepcheck.py" $ATT "$akind" "$L" "$R/podlogs/${label}_rep1" $(ls "$A"/leak/podlog/*_leak_service2-*.log 2>/dev/null) > "$A/stepcheck.txt" 2>&1; scr=$?
    log "$label: $(tail -1 "$A/stepcheck.txt")"
  fi
  grep -q "Error percentage" "$L" 2>/dev/null || fail "$label did NOT finish (read the end of $L)"
  grep -q "Pods already healthy" "$L" && fail "$label skipped a redeploy"
  grep -qE "Speed is 0(\.0*)?," "$L" && fail "$label had a warm-up with 0 req/s"
  [ -f "$R/STOP_FLAG" ] && fail "$label ran while the watchdog raised a HARD flag"
  [ "$FIXA" = 1 ] && [ "${scr:-1}" -ne 0 ] && fail "$label: per-step check NOT OK (see $A/stepcheck.txt)"
  [ -n "$hmode" ] && [ "${crc:-1}" -ne 0 ] && fail "$label: point-B check NOT VALID for every pod life (see $A/nodehold_check.txt)"
  if [ "$cap_s" = 1 ] && [ -n "$hmode" ]; then
    [ "$lrc" -eq 0 ] || fail "$label: capture session failed or found no pauses (exit $lrc)"
    pk=$(grep '^SUMMARY' "$A/leak/leak_result.txt" | grep -o 'B bottleneck: [0-9.]*% of packets, [0-9.]*% of bytes')
    pp=$(echo "$pk" | grep -o '[0-9.]*% of packets' | tr -dc '0-9.'); pb=$(echo "$pk" | grep -o '[0-9.]*% of bytes' | tr -dc '0-9.')
    python3 -c "import sys; sys.exit(0 if float('$pp') <= 2 and float('$pb') <= 2 else 1)" 2>/dev/null || fail "$label: bottleneck leak ${pp:-?}% packets / ${pb:-?}% bytes (limit 2%, or unreadable)"
  fi
  # REPORT-ONLY (not interpreted): counter-corrected errors (summarize_runs.py / slowlog.py), never main.py's raw line
  python3 "$K/summarize_runs.py" "$L" --out "$A/summary" > "$A/summary_console.txt" 2>&1 || true
  log "$label: corrected errors (report-only): $(python3 "$HOME/kit/analysis/corrected_errors.py" "$L" 2>/dev/null | grep CORRECTED | sed 's/^ *//')"
  log "$label: finished"
done <<< "$ORDER"
log "P3 pilot: all 11 arms finished, no stop condition hit"
