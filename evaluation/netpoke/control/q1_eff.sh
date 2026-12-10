#!/bin/bash
# Measure the effective CPU left for the target service (q1_eff) and cgroup throttling, under load, BEFORE any record run (plan section 5).
# Deploys the frozen (freeze) yamls with no injected delay, drives load with wrk for ~75 s, and measures the TARGET node's CPU for 40 s
# in the middle of it. Records nothing in the series; output is saved to ~/results/q1_eff_<node-label>.txt .
#   q1_eff.sh [SPIN_US=800] [TARGET_NODE=worker1]
SP="${1:-800}"; NODE="${2:-worker1}"; K="$HOME/kit/control"; OUT="$HOME/results/q1_eff_$(date +%H%M).txt"
source "$K/ctl_node.sh"; ensure_node_shell "$NODE" || exit 1
MODE=truth "$K/manual_point.sh" yamls-freeze "$SP" > /tmp/q1_deploy.txt 2>&1; tail -2 /tmp/q1_deploy.txt | cut -c1-100
CLIENT=$(kubectl get pod --no-headers | awk '/ubuntu-client/{print $1}' | head -1)
UID_=$(kubectl get pod --no-headers -o custom-columns=N:.metadata.name,U:.metadata.uid | awk '/^service1/{print $2}' | head -1)
[ -n "$UID_" ] || { echo "could not read the service1 pod uid"; exit 1; }
M="$(echo "$UID_" | tr - _)\\|$UID_"; echo "target pod uid: $UID_  (cgroup match: both _ and - spellings)"
NHPUT "$NODE" /tmp/q1_node.sh < "$K/q1_node.sh"
kubectl exec "$CLIENT" -- /wrk/wrk -t8 -c512 --timeout 20s -d75s -L http://service1:80/ > /tmp/q1_wrk.txt 2>&1 &
W=$!; sleep 20
{ echo "q1_eff measurement  spin=${SP}us  node=$NODE  $(date)"; NH "$NODE" "bash /tmp/q1_node.sh 40 \"$M\""; } | tee "$OUT"
wait $W; echo "wrk during the measurement:"; grep -E "Requests/sec|Non-2xx|Socket errors" /tmp/q1_wrk.txt | tee -a "$OUT"
kubectl delete deployment service1 service2 --ignore-not-found --grace-period=1 >/dev/null 2>&1; echo "saved $OUT"
