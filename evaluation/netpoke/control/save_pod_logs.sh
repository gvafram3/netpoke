#!/bin/bash
# Save the full log of the paused service's pod(s) BEFORE they are deleted (Amendment 3: the point-B validity check needs
# Poker's log, and every experiment step redeploys the pods, which deletes their logs).
#   save_pod_logs.sh DIR TAG            e.g. save_pod_logs.sh ~/results/podlogs/net_deep_holdAB_rep1 pre-redeploy
# Env: SLOWPOKE_POD_LOG_PODS = space-separated pod name prefixes (default "service2").
# Called by src/run.sh just before it deletes the old pods (so after the previous step's measurement has ended and before
# the next step's pods exist: outside every measured window) and by run_arm.sh before its final delete.
# One file per pod life: DIR/<UTC time>_<TAG>_<pod name>.log, plus one line per file in DIR/index.tsv:
#   utc  tag  pod  lines  bytes  complete(yes = the log still begins with Poker's first line "FIFO created", i.e. nothing was
#   lost to kubelet log rotation; no = the start is missing, so whole-pod-life counts cannot be used for that pod)  kubectl_rc
#   created (P3 attempt 3: the pod's metadata.creationTimestamp, UTC, e.g. 2026-12-13T13:27:36Z; empty if it could not be read; the
#   P3 checkers attribute a pod life to an arm by this time, see p3_podlives.py)
# Never fails the caller: always exits 0, and each kubectl call is capped at 60 s.
DIR="${1:?dir}"; TAG="${2:?tag}"
mkdir -p "$DIR" || exit 0
[ -f "$DIR/index.tsv" ] || printf "utc\ttag\tpod\tlines\tbytes\tcomplete\tkubectl_rc\tcreated\n" > "$DIR/index.tsv"
for prefix in ${SLOWPOKE_POD_LOG_PODS:-service2}; do
    for pod in $(timeout 60 kubectl get pod -o name 2>/dev/null | grep "^pod/${prefix}-"); do
        name="${pod#pod/}"; utc=$(date -u +%Y%m%dT%H%M%SZ); out="$DIR/${utc}_${TAG}_${name}.log"
        created=$(timeout 30 kubectl get "$pod" -o jsonpath='{.metadata.creationTimestamp}' 2>/dev/null)
        timeout 60 kubectl logs "$pod" > "$out" 2>&1; rc=$?
        lines=$(wc -l < "$out"); bytes=$(wc -c < "$out")
        complete=no; [ "$(head -1 "$out")" = "FIFO created" ] && complete=yes
        printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$utc" "$TAG" "$name" "$lines" "$bytes" "$complete" "$rc" "$created" >> "$DIR/index.tsv"
        echo "[save_pod_logs] $name -> $out ($lines lines, complete=$complete, rc=$rc, created=${created:-UNREAD})"
    done
done
exit 0
