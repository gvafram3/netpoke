#!/bin/bash
# Start, stop or test the point-B node helper (netpoke_noded) on worker2's host, from the control node (Amendment 3).
#   ctl_noded.sh start tbfgate|plug LOGNAME   start it on worker2's default-route NIC (the cap's htb 1:10 leaf must already exist);
#                                             refuses a LOGNAME that already exists in /var/log/netpoke (the helper appends to its log);
#                                             waits for its 'ready' line; exit 1 (and prints the log) if it does not start
#   ctl_noded.sh stop LOGNAME                 SIGTERM, wait until it is gone, print its exit line; exit 1 unless restore_open=OK
#   ctl_noded.sh fetch LOGNAME                print the helper log (from /var/log/netpoke/LOGNAME on worker2)
#   ctl_noded.sh holdtest                     one H and one R over the socket from worker2's host; prints the leaf while held and after
#   ctl_noded.sh status                       is a helper running?
# NODED_PRIO=none|fifo50|nice-20 (start only; open item 2): run the helper under 'chrt -f 50' (SCHED_FIFO, priority 50) or 'nice -n -20';
# the policy, priority and nice value read back from the running helper are printed. Unset = none = unchanged.
# The binary is /usr/local/sbin/netpoke_noded on worker2 (static build of evaluation/netpoke/node/netpoke_noded.c). Socket:
# /run/netpoke/noded.sock (the hold2 yamls mount /run/netpoke into the paused service). Only one helper may run.
source ~/kit/control/ctl_lib.sh; ensure_hostshell || exit 1
CMD="${1:?start|stop|fetch|holdtest|status}"
case "$CMD" in
  start)
    MODE="${2:?tbfgate|plug}"; LOGN="${3:?log name}"
    case "${NODED_PRIO:-none}" in none) PRE="";; fifo50) PRE="chrt -f 50";; nice-20) PRE="nice -n -20";;
      *) echo "NODED_PRIO must be none, fifo50 or nice-20 (not ${NODED_PRIO})"; exit 1;; esac
    H "mkdir -p /run/netpoke /var/log/netpoke
if pgrep -x netpoke_noded >/dev/null; then echo 'a helper is already running:'; pgrep -ax netpoke_noded; exit 1; fi
if [ -e /var/log/netpoke/$LOGN ]; then echo 'helper log /var/log/netpoke/$LOGN already exists: refusing (the helper appends; a reused log mixes runs). Move it aside first.'; exit 1; fi
IF=\$(ip -o -4 route show to default | awk '{print \$5}'); L=/var/log/netpoke/$LOGN
setsid nohup $PRE /usr/local/sbin/netpoke_noded --dev \$IF --mode $MODE --sock /run/netpoke/noded.sock --log \$L < /dev/null > /dev/null 2>&1 &
for i in \$(seq 50); do grep -q ' ready ' \$L 2>/dev/null && break; grep -q ' FATAL ' \$L 2>/dev/null && break; sleep 0.1; done
if grep -q ' ready ' \$L 2>/dev/null; then grep -E ' start | ready ' \$L | sed 's/^/  /'; else echo 'helper did NOT start:'; cat \$L 2>/dev/null; exit 1; fi
P=\$(pgrep -x netpoke_noded); echo \"  priority (NODED_PRIO=${NODED_PRIO:-none}): \$(chrt -p \$P | tr '\\n' ' ') nice=\$(ps -o ni= -p \$P | tr -d ' ')\"";;
  stop)
    LOGN="${2:?log name}"
    H "L=/var/log/netpoke/$LOGN; pkill -TERM -x netpoke_noded; for i in \$(seq 100); do pgrep -x netpoke_noded >/dev/null || break; sleep 0.1; done
if pgrep -x netpoke_noded >/dev/null; then echo 'helper still running after 10 s'; exit 1; fi
tail -1 \$L | sed 's/^/  /'; tail -1 \$L | grep -q 'restore_open=OK'";;
  fetch)
    H "cat /var/log/netpoke/${2:?log name}";;
  holdtest)
    H "python3 - <<'EOF'
import socket, subprocess
IF = subprocess.run(['sh','-c',\"ip -o -4 route show to default | awk '{print \$5}'\"], capture_output=True, text=True).stdout.strip()
leaf = lambda: [l for l in subprocess.run(['tc','qdisc','show','dev',IF], capture_output=True, text=True).stdout.splitlines() if 'parent 1:10' in l or 'parent 10:1' in l]
print('  leaf before:', leaf())
s = socket.socket(socket.AF_UNIX); s.settimeout(2); s.connect('/run/netpoke/noded.sock')
s.send(b'H'); a = s.recv(1); print('  hold answer:', a, ' leaf while held:', leaf())
s.send(b'R'); b = s.recv(1); print('  release answer:', b, ' leaf after:', leaf())
s.close(); raise SystemExit(0 if a == b'K' and b == b'K' else 1)
EOF";;
  status)
    H "pgrep -ax netpoke_noded || echo 'no helper running'";;
  *) echo "usage: ctl_noded.sh start MODE LOG | stop LOG | fetch LOG | holdtest | status"; exit 1;;
esac
