#!/bin/bash
# Run the authors' mutex experiment for one arm.
#   run_arm.sh LABEL YAMLDIR REP [extra main.py args]
#   run_arm.sh phase1_orig yamls-orig 1                 # authors' image, authors' yamls (reproduction)
#   run_arm.sh phase2_freeze yamls-freeze 1             # SIGSTOP only, patched image
#   run_arm.sh phase2_hold   yamls-hold   1             # SIGSTOP + hold
# Env: NUM_EXP (default 10 optimisation levels), THREADS (8), CONNS (512), NUM_REQ (20000), MUTEX=1 for --mutex_lock
set -uo pipefail
export FORCE_REDEPLOY=1   # every experiment must redeploy: new settings only reach the pods at deploy time
LABEL="${1:?label}"; YDIR="${2:?yamls dir name}"; REP="${3:?rep number}"; shift 3
EVAL="$HOME/slowpoke/evaluation/mutex"
[ -d "$EVAL/yamls-orig" ] || cp -r "$EVAL/yamls" "$EVAL/yamls-orig"      # the authors' originals, saved once
[ -d "$EVAL/$YDIR" ] || { echo "no $EVAL/$YDIR (run make_mutex_yamls.py first)"; exit 1; }
restore(){ rm -rf "$EVAL/yamls"; cp -r "$EVAL/yamls-orig" "$EVAL/yamls"; }
trap restore EXIT
rm -rf "$EVAL/yamls"; cp -r "$EVAL/$YDIR" "$EVAL/yamls"
# Amendment 3 open item 1, fix A: NOHOLD_YDIR=<yamls dir> (the arm's freeze yamls) -> copied to yamls/nohold; main.py deploys the
# baseline and ground-truth steps from it (no holds; pauses kept) and the slowdown steps from the arm's yamls. Unset = unchanged.
unset SLOWPOKE_NOHOLD_SUBDIR
if [ -n "${NOHOLD_YDIR:-}" ]; then
    ls "$EVAL/$NOHOLD_YDIR"/*.yaml >/dev/null 2>&1 || { echo "no yamls in $EVAL/$NOHOLD_YDIR (NOHOLD_YDIR)"; exit 1; }
    mkdir "$EVAL/yamls/nohold" && cp "$EVAL/$NOHOLD_YDIR"/*.yaml "$EVAL/yamls/nohold/" || { echo "could not build yamls/nohold"; exit 1; }
    export SLOWPOKE_NOHOLD_SUBDIR=nohold
fi
mkdir -p "$HOME/results"; OUT="$HOME/results/${LABEL}_rep${REP}.log"
EXTRA=""; [ "${MUTEX:-0}" = 1 ] && EXTRA="--mutex_lock"
echo "[run_arm] $LABEL rep$REP  yamls=$YDIR  nohold=${NOHOLD_YDIR:-unset}  -> $OUT   ($(date))"
# Amendment 3: keep the paused service's log of every pod life (src/run.sh saves it before each redeploy, this script
# before its final delete). POD_LOGS=0 switches it off. Files: ~/results/podlogs/<label>_rep<N>/ (index.tsv lists them).
if [ "${POD_LOGS:-1}" = 1 ]; then
    export SLOWPOKE_POD_LOG_DIR="$HOME/results/podlogs/${LABEL}_rep${REP}"
    export SLOWPOKE_POD_LOG_SAVER="$HOME/kit/control/save_pod_logs.sh"
fi
cd "$HOME/slowpoke/evaluation" || exit 1
kubectl delete -f mutex/yamls --ignore-not-found >/dev/null 2>&1
python3 ../src/main.py -b mutex -x service1 -r mix -t "${THREADS:-8}" -c "${CONNS:-512}" \
   --num_exp "${NUM_EXP:-10}" --repetitions 1 --num_req "${NUM_REQ:-20000}" --poker_batch_req 100 $EXTRA "$@" > "$OUT" 2>&1
RC=$?
[ -n "${SLOWPOKE_POD_LOG_DIR:-}" ] && [ -x "${SLOWPOKE_POD_LOG_SAVER:-}" ] && "$SLOWPOKE_POD_LOG_SAVER" "$SLOWPOKE_POD_LOG_DIR" arm-end >> "$OUT" 2>&1
kubectl delete -f mutex/yamls --ignore-not-found >/dev/null 2>&1
grep -E "Error percentage" "$OUT" | tail -1
echo "[run_arm] exit=$RC  log=$OUT"
