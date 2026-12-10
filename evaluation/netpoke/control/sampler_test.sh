#!/bin/bash
# Sampler self-test (~3 min, records nothing): one slowdown point WITH the hold, behind the frozen shallow cap, sampled every 100 ms.
# Shows that (a) the sampler sees the plug qdisc in the pod and the leaf qdisc on the NIC, (b) samples line up with poker's pauses.
#   sampler_test.sh [HOLD_OR_FREEZE_YAMLS=yamls-hold] [PT=400]
Y="${1:-yamls-hold}"; PT="${2:-400}"; K="$HOME/kit/control"; L="sampler_test_$(date +%H%M)"
NETCAP_BURST=64000 "$K/ctl_netcap.sh" 230 pfifo limit 20 | head -1
MODE=slowdown "$K/manual_point.sh" "$Y" "$PT" > /tmp/st_deploy.txt 2>&1; grep -E "READY|ERROR" /tmp/st_deploy.txt | cut -c1-100
"$K/sampler.sh" start
CL=$(kubectl get pod --no-headers | awk '/ubuntu-client/{print $1}')
kubectl exec "$CL" -- /wrk/wrk -t8 -c512 --timeout 20s -d40s -L http://service1:80/ 2>&1 | grep -E "Requests/sec|Non-2xx|Socket"
kubectl logs deploy/service2 --tail=-1 > "$HOME/results/$L.poker.txt" 2>&1
"$K/sampler.sh" stop "$L"
echo "pause lines in the pod log: $(grep -c pause_start "$HOME/results/$L.poker.txt")   plug lines: $(grep -c 'netpoke:' "$HOME/results/$L.poker.txt")"
python3 "$K/sampler_report.py" "$HOME/results/$L.sampler.txt" "$HOME/results/$L.poker.txt" --rate-mbit 230
"$K/ctl_netcap.sh" off >/dev/null 2>&1; kubectl delete deployment service1 service2 --ignore-not-found --grace-period=1 >/dev/null 2>&1; echo "cap removed, pods deleted"
