#!/bin/bash
# In-pause queue sampler (analysis plan section 4). Runs on worker2's host through the helper pod. Every ~100 ms it appends RAW tc output:
#   "T <uptime_s>", then the sch_plug qdisc on eth0 INSIDE the paused service's pod (via the poker process's network namespace),
#   then the bottleneck leaf qdisc (class 1:10) on the host NIC when a cap is on.
# uptime_s is the clock poker prints in its "pause_start/pause_end uptime_s=" lines, so samples can be matched to pauses.
# All parsing is done afterwards by sampler_report.py (raw capture keeps the loop simple and nothing is lost).
#   sampler.sh start          start sampling (returns at once)
#   sampler.sh stop LABEL     stop, copy to ~/results/LABEL.sampler.txt
source ~/kit/control/ctl_lib.sh; ensure_hostshell || exit 1
case "$1" in
start)
  H 'pkill -f sampler_loop 2>/dev/null; rm -f /tmp/sampler.txt
cat > /tmp/sampler_loop.sh <<"LOOP"
#!/bin/bash
IF=$(ip -o -4 route show to default | awk "{print \$5}")
while true; do
  echo "T $(cut -d" " -f1 /proc/uptime)"
  PID=$(pgrep -x poker | head -1)
  if [ -n "$PID" ]; then echo "PLUG"; nsenter -t $PID -n tc -s qdisc show dev eth0 2>/dev/null; fi
  echo "LEAF"; tc -s qdisc show dev $IF 2>/dev/null | grep -A2 "parent 1:10"
  sleep 0.1
done
LOOP
chmod +x /tmp/sampler_loop.sh; (exec -a sampler_loop nohup /tmp/sampler_loop.sh >/tmp/sampler.txt 2>&1 </dev/null &) ; sleep 1; pgrep -f sampler_loop | head -1 | xargs -I{} echo "sampler started (pid {})"';;
stop)
  LABEL="${2:?label}"; H 'pkill -f sampler_loop; sleep 0.3; grep -c "^T " /tmp/sampler.txt' | tail -1 | xargs -I{} echo "samples taken: {}"
  H 'cat /tmp/sampler.txt' > "$HOME/results/${LABEL}.sampler.txt"; echo "saved ~/results/${LABEL}.sampler.txt ($(du -h "$HOME/results/${LABEL}.sampler.txt" | cut -f1))";;
*) echo "usage: sampler.sh start | stop LABEL";;
esac
