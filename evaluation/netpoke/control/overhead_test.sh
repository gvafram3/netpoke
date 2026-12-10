#!/bin/bash
# Overhead of the pause machinery and the hold (analysis plan section 8, supervisor point 7). Zero injected delay everywhere (MODE=truth), so any
# difference between configurations is the cost of the machinery itself, not of a pause.
#   configs: nopoker (service without poker, only if yamls-nopoker exists) | freeze0 (poker, hold OFF, zero delay) | hold0 (poker, hold ON, zero delay)
#   conditions: uncapped | capped (230 Mbit/s, fq_codel)
# Per run: wrk -L for 60 s (throughput, p50, p99, errors), CPU busy % of worker1 and worker2 (vmstat), and, for hold0, the plug counters
# via the sampler (max backlog, drops). Results append to ~/results/overhead.csv. Runs in random order, REPS repetitions. NOT part of the series:
# run ONLY when no series is running.
#   overhead_test.sh [REPS=5]
REPS="${1:-5}"; K="$HOME/kit/control"; CSV="$HOME/results/overhead.csv"; source "$K/ctl_node.sh"
ensure_node_shell worker1 && ensure_node_shell worker2 || exit 1
[ -f "$CSV" ] || echo "rep,config,cap,rps,p50_ms,p99_ms,errors,cpu_w1_busy_pct,cpu_w2_busy_pct,plug_max_backlog_B,plug_drops" > "$CSV"
CONFIGS="freeze0:yamls-freeze hold0:yamls-hold"; [ -d "$HOME/slowpoke/evaluation/mutex/yamls-nopoker" ] && CONFIGS="nopoker:yamls-nopoker $CONFIGS"
ms(){ awk -v v="$1" 'BEGIN{n=v+0; if(v~/us$/)n/=1000; else if(v~/ms$/)n=n; else if(v~/s$/)n*=1000; printf "%.2f",n}'; }
for rep in $(seq 1 "$REPS"); do
  for spec in $(for c in $CONFIGS; do for cap in off 230; do echo "$c:$cap"; done; done | shuf); do
    cfg=${spec%%:*}; rest=${spec#*:}; y=${rest%%:*}; cap=${rest##*:}
    [ -f "$HOME/results/STOP_FLAG" ] && { echo "STOP_FLAG present"; exit 1; }
    if [ "$cap" = off ]; then "$K/ctl_netcap.sh" off >/dev/null 2>&1; else NETCAP_BURST=64000 "$K/ctl_netcap.sh" 230 fq_codel >/dev/null 2>&1; fi
    MODE=truth "$K/manual_point.sh" "$y" 800 > /tmp/oh_deploy.txt 2>&1 || { echo "$rep,$cfg,$cap,DEPLOY_FAILED" >> "$CSV"; continue; }
    CL=$(kubectl get pod --no-headers | awk '/ubuntu-client/{print $1}'|head -1)
    [ "$cfg" = hold0 ] && "$K/sampler.sh" start >/dev/null 2>&1
    NH worker1 'vmstat 5 11 | tail -n +4 | awk "{b+=100-\$15; n++} END{printf \"%.1f\", b/n}" > /tmp/vm.txt' &  V1=$!
    NH worker2 'vmstat 5 11 | tail -n +4 | awk "{b+=100-\$15; n++} END{printf \"%.1f\", b/n}" > /tmp/vm.txt' &  V2=$!
    W=$(kubectl exec "$CL" -- /wrk/wrk -t8 -c512 --timeout 20s -d60s -L http://service1:80/ 2>&1)
    wait $V1 $V2; c1=$(NH worker1 'cat /tmp/vm.txt'); c2=$(NH worker2 'cat /tmp/vm.txt')
    pb=""; pd=""
    if [ "$cfg" = hold0 ]; then "$K/sampler.sh" stop "overhead_${rep}_${cfg}_${cap}" >/dev/null 2>&1
      pb=$(python3 "$K/sampler_report.py" "$HOME/results/overhead_${rep}_${cfg}_${cap}.sampler.txt" | awk '/^plug:/{for(i=1;i<=NF;i++) if($i=="backlog") print $(i+1)}'); pd=$(python3 "$K/sampler_report.py" "$HOME/results/overhead_${rep}_${cfg}_${cap}.sampler.txt" | awk '/^plug:/{print $NF}'); fi
    rps=$(echo "$W" | awk '/Requests\/sec/{print $2}'); p50=$(ms "$(echo "$W" | awk '$1=="50%"{print $2}')"); p99=$(ms "$(echo "$W" | awk '$1=="99%"{print $2}')")
    er=$(echo "$W" | grep -E "Non-2xx|Socket errors" | tr ',' ';' | tr '\n' ' ')
    echo "$rep,$cfg,$cap,$rps,$p50,$p99,\"${er:-none}\",$c1,$c2,${pb:-},${pd:-}" | tee -a "$CSV"
  done
done
"$K/ctl_netcap.sh" off >/dev/null 2>&1; kubectl delete deployment service1 service2 --ignore-not-found --grace-period=1 >/dev/null 2>&1; echo "done -> $CSV"
