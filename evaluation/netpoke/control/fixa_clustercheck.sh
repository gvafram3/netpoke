#!/bin/bash
# Amendment 3 open item 1: FIX A CLUSTER CHECK (declared in AMENDMENT3_DRAFT.md 2026-12-13 before it runs; outside the record; not counted).
#   fixa_clustercheck.sh OUTDIR
# Cap 175 burst 64000, fq_codel gate leaf, helper tbfgate (no priority); run_arm.sh fixacheck_holdAB with yamls-hold2_p3 and
# NOHOLD_YDIR=yamls-freeze_p3, NUM_EXP=1, SLOWPOKE_LEVELS=400 (baseline, ground truth, slowdown); helper stop; p3_check.py
# --holds-slowdown-only; p3_stepcheck.py holdAB; cap off. Negative control: p3_stepcheck.py on attempt 1's p3_fqc_holdAB must be NOT OK.
# Pass (exit 0) = 'Error percentage' in the run log, step check OK, p3_check exit 0, helper restore_open=OK, negative control NOT OK.
OUT="${1:?out dir}"; mkdir -p "$OUT"; K="$HOME/kit/control"; R="$HOME/results"; C="$OUT/console.txt"; LABEL=fixacheck_holdAB
LOGN="fixa_$(date -u +%Y%m%dT%H%M%S).log"   # unique: ctl_noded.sh refuses an existing helper log name
log(){ echo "[fixa $(date -u +%T)] $*" | tee -a "$C"; }
HUP=""; cleanup(){ [ -n "$HUP" ] && "$K/ctl_noded.sh" stop "$LOGN" >> "$C" 2>&1; "$K/ctl_netcap.sh" off >> "$C" 2>&1; echo off > "$R/.expected_cap"; }
trap 'log INTERRUPTED; cleanup; exit 1' INT TERM
[ -f "$R/STOP_FLAG" ] && { log "STOP_FLAG present"; exit 1; }
[ -e "$R/${LABEL}_rep1.log" ] && { log "$R/${LABEL}_rep1.log exists (move it aside first)"; exit 1; }
echo 175 > "$R/.expected_cap"
NETCAP_BURST=64000 NETCAP_LEAF=gate "$K/ctl_netcap.sh" 175 fq_codel > "$OUT/cap.txt" 2>&1 < /dev/null || { log "cap not set"; cleanup; exit 1; }
log "$(head -1 "$OUT/cap.txt")"
"$K/ctl_noded.sh" start tbfgate "$LOGN" > "$OUT/helper_start.txt" 2>&1 < /dev/null || { log "helper did not start"; cleanup; exit 1; }
HUP=1; log "helper up: $(grep priority "$OUT/helper_start.txt")"
NUM_EXP=1 SLOWPOKE_LEVELS=400 NUM_REQ=60000 NOHOLD_YDIR=yamls-freeze_p3 "$K/run_arm.sh" "$LABEL" yamls-hold2_p3 1 < /dev/null > "$OUT/run_arm.txt" 2>&1
log "run_arm: $(tail -1 "$OUT/run_arm.txt")"
"$K/ctl_noded.sh" stop "$LOGN" > "$OUT/helper_stop.txt" 2>&1 < /dev/null; src=$?; HUP=""
"$K/ctl_noded.sh" fetch "$LOGN" > "$OUT/helper.log" 2>&1 < /dev/null
log "helper stopped (exit $src): $(tr '\n' ' ' < "$OUT/helper_stop.txt" | cut -c1-200)"
cleanup; log "cap removed"
L="$R/${LABEL}_rep1.log"; P="$R/podlogs/${LABEL}_rep1"
python3 "$K/p3_check.py" --holds-slowdown-only "$OUT/helper.log" "$P" > "$OUT/nodehold_check.txt" 2>&1; crc=$?
python3 "$K/p3_stepcheck.py" holdAB "$L" "$P" > "$OUT/stepcheck.txt" 2>&1; scr=$?
A1="$R/p3_attempt1_20261212"
python3 "$K/p3_stepcheck.py" holdAB "$A1/p3_fqc_holdAB_rep1.log" "$A1/podlogs/p3_fqc_holdAB_rep1" > "$OUT/stepcheck_negative_attempt1.txt" 2>&1; ncr=$?
log "p3_check --holds-slowdown-only exit $crc: $(tail -1 "$OUT/nodehold_check.txt")"
log "p3_stepcheck exit $scr: $(tail -1 "$OUT/stepcheck.txt")"
log "negative control (attempt 1 fqc_holdAB) exit $ncr: $(tail -1 "$OUT/stepcheck_negative_attempt1.txt")"
ok=1; grep -q "Error percentage" "$L" || { ok=0; log "FAIL: run did not finish"; }
[ $scr -eq 0 ] || { ok=0; log "FAIL: step check"; }; [ $crc -eq 0 ] || { ok=0; log "FAIL: p3_check"; }
[ $src -eq 0 ] || { ok=0; log "FAIL: helper restore"; }; [ $ncr -ne 0 ] || { ok=0; log "FAIL: negative control passed"; }
[ $ok = 1 ] && { log "FIXA CHECK PASS"; exit 0; } || { log "FIXA CHECK FAIL"; exit 1; }
