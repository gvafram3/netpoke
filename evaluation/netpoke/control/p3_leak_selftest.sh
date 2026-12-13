#!/bin/bash
# Amendment 3 P3: STANDALONE CAPTURE-TOOL TEST (declared in AMENDMENT3_DRAFT.md 2026-12-13 before it runs; outside the record; not counted).
#   p3_leak_selftest.sh OUTDIR
# Exactly the fq_codel holdAB arm's setting: cap 175 Mbit/s burst 64000, leaf tbf gate -> fq_codel, helper tbfgate; then ONE p3_leak.sh
# session with yamls-hold2_p3 (a short holdAB run at 400 us, 20 s); then helper stop (restore_open must be OK), helper log, p3_check.py
# on the helper log and the session's pod log, cap off. Pass = SUMMARY with a B and an A leak number, pause markers > 0, the
# 'captured: pod N, host N packets' line, the B-timing table, helper restore_open=OK. Exit 0 = pass.
OUT="${1:?out dir}"; mkdir -p "$OUT"; K="$HOME/kit/control"; R="$HOME/results"; C="$OUT/selftest_console.txt"
LOGN="selftest_$(date -u +%Y%m%dT%H%M%S).log"   # unique: ctl_noded.sh refuses an existing helper log name
log(){ echo "[selftest $(date -u +%T)] $*" | tee -a "$C"; }
cleanup(){ [ -n "$HUP" ] && "$K/ctl_noded.sh" stop "$LOGN" >> "$C" 2>&1; "$K/ctl_netcap.sh" off >> "$C" 2>&1; echo off > "$R/.expected_cap"; }
HUP=""; trap 'log "INTERRUPTED"; cleanup; exit 1' INT TERM
[ -f "$R/STOP_FLAG" ] && { log "STOP_FLAG present, not starting"; exit 1; }
echo 175 > "$R/.expected_cap"
NETCAP_BURST=64000 NETCAP_LEAF=gate "$K/ctl_netcap.sh" 175 fq_codel > "$OUT/cap.txt" 2>&1 < /dev/null || { log "cap not set"; cleanup; exit 1; }
log "$(head -1 "$OUT/cap.txt")"
"$K/ctl_noded.sh" start tbfgate "$LOGN" > "$OUT/helper_start.txt" 2>&1 < /dev/null || { log "helper did not start"; cleanup; exit 1; }
HUP=1; log "helper up (tbfgate)"
"$K/p3_leak.sh" selftest yamls-hold2_p3 "$OUT/leak" < /dev/null > "$OUT/leak_console.txt" 2>&1; lrc=$?
log "p3_leak.sh exit=$lrc"
"$K/ctl_netcap.sh" show > "$OUT/tc.txt" 2>&1 < /dev/null
"$K/ctl_noded.sh" stop "$LOGN" > "$OUT/helper_stop.txt" 2>&1 < /dev/null; src=$?; HUP=""
"$K/ctl_noded.sh" fetch "$LOGN" > "$OUT/helper.log" 2>&1 < /dev/null
log "helper stopped (exit $src): $(tr '\n' ' ' < "$OUT/helper_stop.txt" | cut -c1-220)"
mkdir -p "$OUT/empty_podlogs"
python3 "$K/p3_check.py" "$OUT/helper.log" "$OUT/empty_podlogs" $(ls "$OUT"/leak/podlog/*_leak_service2-*.log 2>/dev/null) > "$OUT/nodehold_check.txt" 2>&1; crc=$?
log "p3_check exit=$crc: $(tail -1 "$OUT/nodehold_check.txt")"
cleanup; log "cap removed"
L="$OUT/leak/leak_result.txt"; ok=1
grep -q '^SUMMARY.*B bottleneck: [0-9.]*% of packets, [0-9.]*% of bytes.*A pod: [0-9.]*% of packets' "$L" || { ok=0; log "FAIL: no B/A leak number"; }
grep -Eq 'pause_start=[1-9][0-9]* pause_end=[1-9]' "$L" || { ok=0; log "FAIL: no pause markers"; }
grep -Eq 'captured: pod [0-9]+, host [0-9]+ packets' "$L" || { ok=0; log "FAIL: no 'captured' line"; }
grep -q 'B-timing (worker2 NIC): TIMING' "$L" || { ok=0; log "FAIL: no timing table"; }
[ $src -eq 0 ] || { ok=0; log "FAIL: helper did not exit with restore_open=OK"; }
log "p3_check (reported): exit $crc"
[ $ok = 1 ] && { log "SELFTEST PASS"; exit 0; } || { log "SELFTEST FAIL"; exit 1; }
