#!/bin/bash
# In-pause queue sampler (analysis plan section 4). Runs on worker2's host through the helper pod. Every ~10 ms (as fast as the tools allow) it appends RAW tc output:
#   "T <uptime_s>", then the sch_plug qdisc on eth0 INSIDE the paused service's pod (via the poker process's network namespace),
#   then the bottleneck leaf qdisc (class 1:10) on the host NIC when a cap is on.
# uptime_s is the clock poker prints in its "pause_start/pause_end uptime_s=" lines, so samples can be matched to pauses.
# All parsing is done afterwards by sampler_report.py (raw capture keeps the loop simple and nothing is lost).
#   sampler.sh start          start sampling (returns at once)
#   sampler.sh stop LABEL     stop, copy to ~/results/LABEL.sampler.txt
source ~/kit/control/ctl_lib.sh; ensure_hostshell || exit 1
case "$1" in
start)
  H '[ -f /tmp/sampler.pid ] && kill $(cat /tmp/sampler.pid) 2>/dev/null; rm -f /tmp/sampler.txt /tmp/sampler.pid
cat > /tmp/sampler_loop.sh <<"LOOP"
#!/bin/bash
echo $$ > /tmp/sampler.pid
IF=$(ip -o -4 route show to default | awk "{print \$5}")
while true; do
  echo "T $(cut -d" " -f1 /proc/uptime)"
  PID=$(pgrep -x poker | head -1)
  if [ -n "$PID" ]; then echo "PLUG"; nsenter -t $PID -n tc -s qdisc show dev eth0 2>/dev/null; fi
  echo "LEAF"; tc -s qdisc show dev $IF 2>/dev/null | grep -A2 "parent 1:10"
  sleep 0.003
done
LOOP
chmod +x /tmp/sampler_loop.sh; setsid nohup /tmp/sampler_loop.sh >/tmp/sampler.txt 2>&1 </dev/null & sleep 1.5; echo "sampler started (pid $(cat /tmp/sampler.pid 2>/dev/null)), samples so far: $(grep -c "^T " /tmp/sampler.txt)"';;
stop)
  LABEL="${2:?label}"; H 'kill $(cat /tmp/sampler.pid) 2>/dev/null; sleep 0.5; grep -c "^T " /tmp/sampler.txt' | tail -1 | xargs -I{} echo "samples taken: {}"
  H 'cat /tmp/sampler.txt' > "$HOME/results/${LABEL}.sampler.txt"; echo "saved ~/results/${LABEL}.sampler.txt ($(du -h "$HOME/results/${LABEL}.sampler.txt" | cut -f1))";;
*) echo "usage: sampler.sh start | stop LABEL";;
esac
