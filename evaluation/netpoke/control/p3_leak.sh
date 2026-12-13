#!/bin/bash
# Amendment 3 P3: one 400 us capture session right after an arm, with that arm's cap, leaf and (holdAB) helper still in place.
#   p3_leak.sh LABEL YAMLS-DIR OUTDIR [seconds=20]
# Method = ctl_leak.sh (Phase 3/5): manual_point.sh deploys the slowdown point p_t=400 with the arm's yamls, wrk drives load for
# SECONDS, tcpdump captures (B) worker2's NIC: Weave UDP 6783/6784 sent by worker2 = what has LEFT the bottleneck qdisc (the
# packet tap sees egress after the qdisc), and (A) the paused pod's eth0. Poker's pause markers come from the pod log, which is
# saved (save_pod_logs.sh, tag leak) so the point-B check can also use this pod life.
# Declared check (b): the leak is computed ONLY if the saved pod log has pause markers (pause_start and pause_end both > 0);
# otherwise it prints 'PAUSES: NONE' and exits 2. Exit 1 = the session could not run. Result line: 'SUMMARY ...' (then the pod-wait line).
# P3 attempt 3: on EVERY exit path the session deletes its deployments and waits until no service1/service2 pod is left
# (wait_pods_gone.sh, 120 s); if pods are still there it says so and exits 3 (overrides 0/1/2), so nothing new starts on top of them.
source ~/kit/control/ctl_lib.sh; readonly NS HP   # NS/HP name the worker2 host-shell pod; never reuse these names here
ensure_hostshell || exit 1
LABEL="${1:?label}"; YDIR="${2:?yamls dir}"; OUT="${3:?out dir}"; SECS="${4:-20}"; PT=400
mkdir -p "$OUT"; R="$OUT/leak_result.txt"; : > "$R"
say(){ echo "$*" | tee -a "$R"; }
fin(){ rc=$?; trap - EXIT; kubectl delete deployment service1 service2 --ignore-not-found > /dev/null 2>&1
       w=$(~/kit/control/wait_pods_gone.sh 120 "after the capture session $LABEL" 2>&1); wrc=$?; say "  $w"
       [ $wrc -eq 0 ] || { say "PODS NOT GONE after the capture session (exit 3)"; exit 3; }; exit $rc; }
trap fin EXIT
say "===== P3 capture session: $LABEL $YDIR p_t=$PT ${SECS}s $(date -u '+%F %T') UTC"
H "mkdir -p /root/netpoke_leak"; HPUT /root/netpoke_leak/leak_by_uptime.py < ~/kit/tests/leak_by_uptime.py
HPUT /root/netpoke_leak/leak_pause_timing.py < ~/kit/tests/leak_pause_timing.py
~/kit/control/manual_point.sh "$YDIR" "$PT" > "$OUT/manual_point.txt" 2>&1 || { say "manual_point FAILED: $(tail -3 "$OUT/manual_point.txt" | tr '\n' ' ')"; exit 1; }
say "  $(grep -E '^gate:' "$OUT/manual_point.txt" | tail -1)"
P=$(kubectl get pod -o name | grep "^pod/service2-"); POD_IP=$(kubectl get $P -o jsonpath={.status.podIP})
[ -n "$POD_IP" ] || { say "no service2 pod IP"; exit 1; }
say "  service2 ${P#pod/} ip $POD_IP NETPOKE=$(kubectl exec $P -- sh -c 'echo $SLOWPOKE_NETPOKE') NODE_HOLD_SOCK=$(kubectl exec $P -- sh -c 'echo ${SLOWPOKE_NODE_HOLD_SOCK:-unset}')"
H "CID=\$(docker ps -q --filter name=k8s_service2_service2 | head -1); PID=\$(docker inspect -f '{{.State.Pid}}' \$CID)
IF=\$(ip -o -4 route show to default | awk '{print \$5}'); HIP=\$(hostname -I | cut -d' ' -f1)
rm -f /root/netpoke_leak/cap_pod.txt /root/netpoke_leak/cap_host.txt
python3 -c 'import time; print(repr(time.time()-time.clock_gettime(time.CLOCK_BOOTTIME)), repr(time.time()-time.clock_gettime(time.CLOCK_MONOTONIC)))' > /root/netpoke_leak/off.txt
setsid nohup timeout $((SECS+90)) nsenter -t \$PID -n tcpdump -n -tt -l -s 96 -i eth0 'src host $POD_IP and tcp' > /root/netpoke_leak/cap_pod.txt 2>/root/netpoke_leak/cap_pod.err < /dev/null &
setsid nohup timeout $((SECS+90)) tcpdump -q -n -tt -l -s 96 -i \$IF \"udp and (dst port 6784 or dst port 6783) and src host \$HIP\" > /root/netpoke_leak/cap_host.txt 2>/root/netpoke_leak/cap_host.err < /dev/null &
sleep 2; echo \"  captures running (pid \$PID, \$IF)\"" | tee -a "$R"
CL=$(kubectl get pod -o name | grep ubuntu-client | head -1)
kubectl exec $CL -- /wrk/wrk -t8 -c512 --timeout 20s -d${SECS}s http://service1:80/ 2>&1 | grep -E "requests in|Requests/sec|Socket errors|Non-2xx" | sed 's/^/  /' | tee -a "$R"
H "pkill -f '[t]cpdump .*-tt -l -s 96'; sleep 1; echo \"  captured: pod \$(wc -l < /root/netpoke_leak/cap_pod.txt), host \$(wc -l < /root/netpoke_leak/cap_host.txt) packets\"" | tee -a "$R"
~/kit/control/save_pod_logs.sh "$OUT/podlog" leak >> "$R" 2>&1
PL=$(ls -t "$OUT"/podlog/*_leak_service2-*.log 2>/dev/null | head -1)
[ -n "$PL" ] || { say "pod log NOT saved"; exit 1; }
grep pause_ "$PL" > "$OUT/markers.txt"; NPS=$(grep -c pause_start "$OUT/markers.txt"); NPE=$(grep -c pause_end "$OUT/markers.txt")
say "  pause markers in the pod log: pause_start=$NPS pause_end=$NPE"
if [ "$NPS" -eq 0 ] || [ "$NPE" -eq 0 ]; then say "PAUSES: NONE -> Poker did not pause; leak NOT computed"; say "SUMMARY $LABEL | PAUSES NONE | leak not computed"; exit 2; fi
HPUT /root/netpoke_leak/markers.txt < "$OUT/markers.txt"
H 'read OB OM < /root/netpoke_leak/off.txt
for w in "A pod eth0|/root/netpoke_leak/cap_pod.txt" "B worker2 NIC (bottleneck exit)|/root/netpoke_leak/cap_host.txt"; do
  python3 /root/netpoke_leak/leak_by_uptime.py ${w##*|} /root/netpoke_leak/markers.txt $OB 2 "${w%%|*}" 2>&1 || python3 /root/netpoke_leak/leak_by_uptime.py ${w##*|} /root/netpoke_leak/markers.txt $OM 2 "${w%%|*}" 2>&1
done' | tee -a "$R"
# REPORT-ONLY (user request 2026-12-13): when, inside each pause, the packets at point B occur (no guard; changes no rule, no exit code)
H 'read OB OM < /root/netpoke_leak/off.txt
python3 /root/netpoke_leak/leak_pause_timing.py /root/netpoke_leak/cap_host.txt /root/netpoke_leak/markers.txt $OB "B-timing (worker2 NIC)" 2>&1 || python3 /root/netpoke_leak/leak_pause_timing.py /root/netpoke_leak/cap_host.txt /root/netpoke_leak/markers.txt $OM "B-timing (worker2 NIC)" 2>&1' | tee -a "$R" || true
H "gzip -c /root/netpoke_leak/cap_host.txt" > "$OUT/cap_host.txt.gz"; H "gzip -c /root/netpoke_leak/cap_pod.txt" > "$OUT/cap_pod.txt.gz"
a=$(grep -A2 "^A pod" "$R" | grep -o "LEAK = [0-9.na]*% of packets, [0-9.na]*% of bytes" | head -1)
b=$(grep -A2 "^B worker2" "$R" | grep -o "LEAK = [0-9.na]*% of packets, [0-9.na]*% of bytes" | head -1)
n=$(grep "^B worker2" "$R" | grep -o "[0-9]* pauses analysed" | head -1)
say "SUMMARY $LABEL | B bottleneck: ${b#LEAK = } (${n:-no pauses analysed}) | A pod: ${a#LEAK = }"
[ -n "$b" ] || exit 1
