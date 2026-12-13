#!/bin/bash
# P3 attempt 3: pod-life attribution tested on the REAL attempt-2 case (fixtures/p3_attempt2_realcase.tar.gz, see its README.txt).
# Attempt 2 stopped because service2-76879c775c-smjvg, the capture-session pod of p3_pf1000_holdA (created 13:27:36), was filed as the
# first pod life of p3_pf1000_freeze (arm start 13:28:13). The same had happened unnoticed with service2-76879c775c-dvc7b (fqc_holdA's
# capture pod) in p3_pf1000_holdA, and with pf20_freeze's arm-end pod service2-6b87b4fd86-zkb5s in p3_fqc_freeze.
#   tests/p3_realcase_test.sh            (unpacks into a temp dir)
T="$(cd "$(dirname "$0")" && pwd)"; C="$T/../control"; A="$T/../analysis"; W=$(mktemp -d); cd "$W" || exit 1
tar xzf "$T/fixtures/p3_attempt2_realcase.tar.gz"; X="$W/p3_attempt2_realcase/results"; O="$X/p3_attempt2_20261213"
pass=0; n=0
chk(){ # name expected-exit grep-pattern-that-must-appear(or -) command...
  local nm=$1 want=$2 pat=$3; shift 3; n=$((n+1)); "$@" > "$nm.out" 2>&1; local got=$?
  local seen=yes; [ "$pat" != - ] && ! grep -q -- "$pat" "$nm.out" && seen=no
  if [ $got = $want ] && [ $seen = yes ]; then pass=$((pass+1)); r=PASS; else r=FAIL; fi
  echo "$r $nm (exit $got, expected $want; required line: $([ "$pat" = - ] && echo none || echo $seen)): $(tail -1 "$nm.out" | cut -c1-150)"; }
FRZ=($X/p3_pf1000_freeze_rep1.log $X/podlogs/p3_pf1000_freeze_rep1)
chk R1_pf1000_freeze 0 "smjvg.log: FOREIGN (created 2026-12-13T13:27:36Z.*EXCLUDED.*p3_pf1000_holdA/leak/podlog/20261213T132805Z_leak_service2-76879c775c-smjvg.log" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T13:28:13Z --known $X/podlogs --known $O freeze "${FRZ[@]}"
chk R2_no_capture_folder_known 1 "smjvg.log: FOREIGN.*NOT MATCHED" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T13:28:13Z --known $X/podlogs freeze "${FRZ[@]}"
cp -r "$O" "$W/o_changed"; echo >> "$W/o_changed/p3_pf1000_holdA/leak/podlog/20261213T132805Z_leak_service2-76879c775c-smjvg.log"
chk R3_capture_copy_differs 1 "smjvg.log: FOREIGN.*NOT MATCHED" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T13:28:13Z --known $X/podlogs --known "$W/o_changed" freeze "${FRZ[@]}"
chk R4_pf1000_holdA 0 "slowdown 4)" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T13:06:32Z --known $X/podlogs --known $O holdA $X/p3_pf1000_holdA_rep1.log \
    $X/podlogs/p3_pf1000_holdA_rep1 $O/p3_pf1000_holdA/leak/podlog/20261213T132805Z_leak_service2-76879c775c-smjvg.log
grep -q "dvc7b.log: FOREIGN.*EXCLUDED.*p3_fqc_holdA/leak/podlog" R4_pf1000_holdA.out || { echo "FAIL R4: dvc7b not excluded as fqc_holdA's capture pod"; pass=$((pass-1)); }
chk R5_fqc_freeze 0 "zkb5s.log: FOREIGN (created 2026-12-13T12:21:44Z.*EXCLUDED.*p3_pf20_freeze_rep1/20261213T122407Z_arm-end" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T12:24:11Z --known $X/podlogs --known $O freeze $X/p3_fqc_freeze_rep1.log $X/podlogs/p3_fqc_freeze_rep1
cp -r $X/podlogs/p3_pf1000_freeze_rep1 "$W/nocreated"; sed -i 's/\t2026-12-13T[0-9:]*Z$/\t/' "$W/nocreated/index.tsv"
chk R6_no_created 1 "NOT ATTRIBUTABLE" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T13:28:13Z --known $X/podlogs --known $O freeze $X/p3_pf1000_freeze_rep1.log "$W/nocreated"
chk R7_start_before_stray 1 "smjvg.log: slowdown (delay 200) pauses=256 A_lines=513.*NOT OK" \
    python3 $C/p3_stepcheck.py --arm-start 2026-12-13T13:27:00Z --known $X/podlogs --known $O freeze "${FRZ[@]}"
: > empty_helper.log
chk R8_extra_hold_labels 0 "^ *baseline *service2-76db5d585b-5vvpz" \
    python3 $A/extra_hold.py --arm-start 2026-12-13T13:06:32Z --known $X/podlogs --known $O empty_helper.log $X/podlogs/p3_pf1000_holdA_rep1
echo "$pass/$n passed"; grep -h "FOREIGN" R1_*.out R4_*.out R5_*.out | sed 's/^/   /'; [ $pass = $n ]
