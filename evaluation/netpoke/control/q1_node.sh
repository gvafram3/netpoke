#!/bin/bash
# Runs ON a node's host (via ctl_node.sh). Measures, over SECS seconds, where the node's CPU goes.
#   q1_node.sh SECS POD_UID_MATCH
# POD_UID_MATCH: text that identifies the target pod's cgroup path (the pod uid with - replaced by _ ; any partial match works).
# Output: total CPU use in cores, cores used by the TARGET pod's processes, cores used by everything else (container runtime, kubelet,
# weave, wrk helper pods, kernel threads...) with the top 6 other consumers, CPU steal, and the target pod's cgroup throttling counters.
SECS="${1:-30}"; MATCH="${2:-NOMATCH}"; HZ=$(getconf CLK_TCK); NCPU=$(nproc)
snap(){ for p in /proc/[0-9]*; do pid=${p#/proc/}; [ -r $p/stat ] || continue
  s=$(cat $p/stat 2>/dev/null) || continue; c=$(echo "$s" | sed 's/.*) //' | awk '{print $12+$13}'); n=$(echo "$s" | sed 's/^[0-9]* (\(.*\)) .*/\1/' | tr ' ' '_')
  if grep -q "$MATCH" $p/cgroup 2>/dev/null; then g=T; else g=O; fi; echo "$pid $n $c $g"; done; }
cpu(){ awk '/^cpu /{print $2+$3+$4+$7+$8, $9, $5}' /proc/stat; }
tp=$(for p in /proc/[0-9]*; do grep -l "$MATCH" $p/cgroup 2>/dev/null; done | head -1)
thr(){ [ -n "$tp" ] && { cg=$(sed 's/^0:://' $tp 2>/dev/null | head -1); cat /sys/fs/cgroup$cg/cpu.stat 2>/dev/null | grep -E "nr_periods|nr_throttled|throttled_usec" | tr '\n' ' '; }; }
A=$(snap); CA=$(cpu); TA=$(thr); sleep $SECS; B=$(snap); CB=$(cpu); TB=$(thr)
awk -v hz=$HZ -v secs=$SECS -v ncpu=$NCPU -v ca="$CA" -v cb="$CB" -v ta="$TA" -v tb="$TB" '
  FNR==NR { a[$1]=$3; next }
  { d=$3-a[$1]; if(d<0||!($1 in a)) d=($1 in a)?0:$3; if($4=="T") tgt+=d; else { oth+=d; byc[$2]+=d } }
  END { split(ca,x," "); split(cb,y," "); tot=(y[1]-x[1])/hz/secs; stl=(y[2]-x[2])/hz/secs; idl=(y[3]-x[3])/hz/secs
    printf "CPUs: %d   total busy: %.2f cores   idle: %.2f   steal: %.3f cores (%.2f%% of capacity)\n", ncpu, tot, idl, stl, 100*stl/ncpu
    printf "target pod processes: %.2f cores   everything else: %.2f cores\n", tgt/hz/secs, oth/hz/secs
    printf "q1_eff (cores left for the target = CPUs - everything else): %.2f   (nominal q1 = %d)\n", ncpu-oth/hz/secs, ncpu
    print "top other consumers (cores):"; n=0
    for(k in byc) print byc[k]/hz/secs, k | "sort -rn | head -6"; close("sort -rn | head -6")
    print "target pod cgroup throttling  before: " ta; print "                              after:  " tb }
' <(echo "$A") <(echo "$B")
