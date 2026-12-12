#!/bin/bash
# Run one or more experiment arms for several repetitions, INTERLEAVED, stop early if a run fails, then print the summary tables.
#   run_series.sh REPS label:yamls-dir [label:yamls-dir ...]
#   run_series.sh 3 phase1_nolock:yamls-orig
#   run_series.sh 3 phase5_hold:yamls-hold phase5_freeze:yamls-freeze
# Optional per-arm bottleneck:  label:yamls-dir:CAP_MBIT[:QUEUE[:n2]]   (5th field n2 = add the N2 delay/jitter: netem 5 ms, 2 ms jitter)   (QUEUE words joined by _ ; default fq_codel = the deep queue)
#   run_series.sh 5 net_deep_hold:yamls-hold:230 net_deep_freeze:yamls-freeze:230 net_shallow_hold:yamls-hold:230:pfifo_limit_20
# The cap is (re)applied before EVERY run of that arm and removed after it, so deep and shallow arms interleave in one session and each
# arm's own ground truth is measured through the same cap and queue as its slowdown run. burst is the frozen NETCAP_BURST (default 64000).
# The tc counters (drops, backlog) of each run are saved next to the log as ~/results/<label>_rep<N>.tc.txt.
# Start it inside screen on the control node; watch it from the other window with ./cluster/watch.sh
REPS="${1:?repetitions}"; shift; [ $# -ge 1 ] || { echo "give at least one label:yamls-dir"; exit 1; }
START=$(date +%s); mkdir -p "$HOME/results"
for rep in $(seq "${REP_START:-1}" "$REPS"); do   # REP_START (default 1) lets a stopped series resume inside a repetition: REP_START=5 with REPS=5 runs repetition 5 only
  # arm order is shuffled afresh for every repetition (analysis plan: randomised order); the order used is printed and kept in the console log
  ORDER=$(printf '%s\n' "$@" | shuf); echo "[series] rep$rep order: $(echo $ORDER)"
  for spec in $ORDER; do
    IFS=: read -r label y cap queue cond <<< "$spec"; queue="${queue//_/ }"
    NETEM=""; [ "$cond" = n2 ] && NETEM="delay 5ms 2ms distribution normal"   # 5th field "n2" = second network condition (declared, not tuned)
    # tripwire watchdog (watchdog.sh): a hard flag means the harness is unhealthy -> do not start another arm
    if [ -f "$HOME/results/STOP_FLAG" ]; then echo "[series] STOP_FLAG present -> not starting $label rep$rep. Reasons:"; cat "$HOME/results/STOP_FLAG"; exit 1; fi
    # never overwrite an existing log (run_arm.sh writes with ">"): a finished or flagged arm is moved aside by hand first
    if [ -s "$HOME/results/${label}_rep${rep}.log" ]; then echo "[series] $HOME/results/${label}_rep${rep}.log already exists -> refusing to overwrite it. Move it aside first."; exit 1; fi
    echo "${cap:-off}" > "$HOME/results/.expected_cap"   # what the watchdog should find on worker2's NIC during this arm
    if [ -n "$cap" ]; then
      NETCAP_NETEM="$NETEM" NETCAP_BURST="${NETCAP_BURST:-64000}" "$HOME/kit/control/ctl_netcap.sh" "$cap" $queue > "$HOME/results/${label}_rep${rep}.cap.txt" 2>&1 \
        || { echo "[series] $label rep$rep: cap NOT applied -> stopping. See ~/results/${label}_rep${rep}.cap.txt"; exit 1; }
      cat "$HOME/results/${label}_rep${rep}.cap.txt" | head -1
    else
      "$HOME/kit/control/ctl_netcap.sh" off > /dev/null 2>&1   # uncapped arm: make sure no cap is left from a previous arm
    fi
    "$HOME/kit/control/run_arm.sh" "$label" "$y" "$rep" || true
    if [ -n "$cap" ]; then "$HOME/kit/control/ctl_netcap.sh" show > "$HOME/results/${label}_rep${rep}.tc.txt" 2>&1; "$HOME/kit/control/ctl_netcap.sh" off > /dev/null 2>&1; fi
    if ! grep -q "Error percentage" "$HOME/results/${label}_rep${rep}.log" 2>/dev/null; then
      echo "[series] $label rep$rep did NOT finish -> stopping so no time is wasted. Read the end of ~/results/${label}_rep${rep}.log"; exit 1; fi
    if grep -q "Pods already healthy" "$HOME/results/${label}_rep${rep}.log"; then
      echo "[series] $label rep$rep SKIPPED a redeploy (stale settings) -> result invalid, stopping."; exit 1; fi
    if grep -qE "Speed is 0(\.0*)?," "$HOME/results/${label}_rep${rep}.log"; then
      echo "[series] $label rep$rep had a warm-up with 0 req/s (a stalled measurement) -> result invalid, stopping."; exit 1; fi
    if [ -f "$HOME/results/STOP_FLAG" ]; then echo "[series] $label rep$rep ran while the watchdog raised a HARD flag -> this run is NOT valid. Reasons:"; cat "$HOME/results/STOP_FLAG"; exit 1; fi
    echo "[series] $label rep$rep finished ($(( ($(date +%s)-START)/60 )) min since start)"
  done
done
files=""; for spec in "$@"; do files="$files $HOME/results/${spec%%:*}_rep*.log"; done
python3 "$HOME/kit/control/summarize_runs.py" $files
