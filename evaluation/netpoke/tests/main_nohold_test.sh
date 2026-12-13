#!/bin/bash
# Unit test of fix A in src/main.py (open item 1): with SLOWPOKE_NOHOLD_SUBDIR the baseline and ground-truth steps (and their reruns) get
# SLOWPOKE_YAML_SUBDIR=<nohold>, the slowdown steps (and their reruns) do not; unset = no step gets it (unchanged); a missing or empty
# nohold folder, or SLOWPOKE_YAML_SUBDIR set as well, refuses to run. A fake run.sh records each call's step order and deploy folder and
# fails the FIRST ground-truth call and the FIRST slowdown call once, to exercise both rerun paths.
#   tests/main_nohold_test.sh            (no cluster; makes a temp dir)
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"; W=$(mktemp -d); pass=0; n=0
mkdir -p "$W/top/src" "$W/top/evaluation/mutex/yamls/nohold" "$W/top/evaluation/mutex/yamls/emptyd"
touch "$W/top/evaluation/mutex/yamls/nohold/service2.yaml"
cat > "$W/top/src/run.sh" <<'EOF'
#!/bin/bash
# fake run.sh: one line per call -> calls.txt ; delay>0 on service2 marks a slowdown step
d=${SLOWPOKE_DELAY_MICROS_SERVICE2:-0}; kind=$([ "${d%.*}" != "0" ] && echo slowdown || echo nodelay)
k=$(grep -c "^$kind " "$CALLS" 2>/dev/null); echo "$kind subdir=${SLOWPOKE_YAML_SUBDIR:-none}" >> "$CALLS"
# fail the 2nd no-delay call (= first ground truth) and the 1st slowdown call once -> main.py's rerun paths
if { [ "$kind" = nodelay ] && [ "$k" = 1 ]; } || { [ "$kind" = slowdown ] && [ "$k" = 0 ]; }; then exit 1; fi
echo "stop time: 10.0"
EOF
run(){ ( cd "$REPO/src" && SLOWPOKE_TOP="$W/top" CALLS="$W/calls.txt" SLOWPOKE_LEVELS=400,560,760 "$@" \
        python3 main.py -b mutex -x service1 -r mix -t 1 -c 1 --num_exp 3 --repetitions 1 --num_req 100 --poker_batch_req 100 ) > "$W/out.txt" 2>&1; }
check(){ n=$((n+1)); if [ "$1" = "$2" ]; then pass=$((pass+1)); echo "PASS $3"; else echo "FAIL $3"; echo "   got:      $1"; echo "   expected: $2"; fi; }
# 1) fix A on: 1 baseline + 3 truth (+1 rerun) + 3 slowdown (+1 rerun) = 9 calls
rm -f "$W/calls.txt"; run env SLOWPOKE_NOHOLD_SUBDIR=nohold; rc=$?
got=$(tr '\n' ';' < "$W/calls.txt")
exp="nodelay subdir=nohold;nodelay subdir=nohold;nodelay subdir=nohold;slowdown subdir=none;slowdown subdir=none;nodelay subdir=nohold;slowdown subdir=none;nodelay subdir=nohold;slowdown subdir=none;"
check "$rc|$got" "0|$exp" "fix A on: baseline/truth (and the truth rerun) from nohold, slowdown (and its rerun) from the arm's yamls"
check "$(grep -c '\[exp\] step=' "$W/out.txt")|$(grep -c 'step=slowdown yamls=arm' "$W/out.txt")|$(grep -c 'yamls=nohold (nohold)' "$W/out.txt")" "9|4|5" "each call prints its step and yamls"
# 2) unset: unchanged, no call gets SLOWPOKE_YAML_SUBDIR, no step line
rm -f "$W/calls.txt"; run env; rc=$?
check "$rc|$(grep -c 'subdir=none' "$W/calls.txt")|$(grep -c 'subdir=nohold' "$W/calls.txt")|$(grep -c '\[exp\] step=' "$W/out.txt")" "0|9|0|0" "unset: unchanged"
# 3) refusals
rm -f "$W/calls.txt"; run env SLOWPOKE_NOHOLD_SUBDIR=missing; rc=$?
check "$([ $rc -ne 0 ] && echo refused)|$([ -f "$W/calls.txt" ] && echo ran || echo none)" "refused|none" "missing nohold folder: refused before any run"
rm -f "$W/calls.txt"; run env SLOWPOKE_NOHOLD_SUBDIR=emptyd; rc=$?
check "$([ $rc -ne 0 ] && echo refused)|$([ -f "$W/calls.txt" ] && echo ran || echo none)" "refused|none" "empty nohold folder: refused"
rm -f "$W/calls.txt"; run env SLOWPOKE_NOHOLD_SUBDIR=nohold SLOWPOKE_YAML_SUBDIR=other; rc=$?
check "$([ $rc -ne 0 ] && echo refused)|$([ -f "$W/calls.txt" ] && echo ran || echo none)" "refused|none" "both subdir variables set: refused"
echo "$pass/$n passed"; [ $pass = $n ]
