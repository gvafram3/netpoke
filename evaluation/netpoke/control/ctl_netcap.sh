#!/bin/bash
# Control-node version of netcap.sh: cap worker2's pod data (Weave UDP 6783/6784) at <Mbit/s> with a chosen bottleneck queue.
#   ctl_netcap.sh <Mbit/s | off | show> [queue, default fq_codel]      e.g.  ctl_netcap.sh 175 pfifo limit 20
# Optional NETCAP_NETEM='delay 5ms 2ms distribution normal' adds the N2 delay/jitter condition (netem at the root, bottleneck chain below it).
# Optional environment variable NETCAP_BURST (integer, bytes) sets the htb burst/cburst of the capped class, e.g.
#   NETCAP_BURST=64000 ctl_netcap.sh 230
# When it is not set, htb picks its own default burst (about 1600 b), exactly as before.
# Optional NETCAP_LEAF (Amendment 3) chooses what sits under htb class 1:10 at handle 10:. Unset = the queue given on the command line,
# exactly as before. The structure is built OPEN in every arm; only the node helper (netpoke_noded) closes it, in holdAB arms.
#   NETCAP_LEAF=gate  ctl_netcap.sh 175 fq_codel      tbf gate at 10: (open: rate 10gbit burst 64000 limit 10240) -> fq_codel at 30:
#                                                    (the queue argument must be fq_codel: the gate is used only in fq_codel arms)
#   NETCAP_LEAF=plug NETCAP_PLUG_BYTES=30280   ctl_netcap.sh 175   plug byte FIFO at 10:, limit 30280 B (20 x 1514), released
#   NETCAP_LEAF=plug NETCAP_PLUG_BYTES=1514000 ctl_netcap.sh 175   plug byte FIFO at 10:, limit 1514000 B (1000 x 1514), released
#                                                    (no queue argument; a new plug starts BLOCKED, so it is released at once)
set -o pipefail
[[ -z "${NETCAP_BURST:-}" || "${NETCAP_BURST}" =~ ^[0-9]+$ ]] || { echo "NETCAP_BURST must be an integer number of bytes"; exit 1; }
source ~/kit/control/ctl_lib.sh; ensure_hostshell || exit 1
A="${1:?Mbit/s | off | show}"; shift; LEAF="${*:-fq_codel}"
# What goes under 1:10 (LEAFCMD) and how the 'cap set' line describes it (DESC). Unset NETCAP_LEAF: the same command and text as before.
# Checked only when a cap is being set, so 'off' and 'show' (watchdog, run_series) never fail because of these variables.
# Default (also used by 'off' and 'show', whose generated script must still parse): exactly the old command and text.
LEAFCMD="tc qdisc add dev \$IF parent 1:10 handle 10: $LEAF"; DESC="$LEAF"
[[ "$A" == off || "$A" == show ]] || case "${NETCAP_LEAF:-}" in
  "")   ;;
  gate) [[ "$LEAF" =~ ^fq_codel( |$) ]] || { echo "NETCAP_LEAF=gate needs the queue fq_codel (got: $LEAF)"; exit 1; }
        LEAFCMD="tc qdisc add dev \$IF parent 1:10 handle 10: tbf rate 10gbit burst 64000 limit 10240 && tc qdisc add dev \$IF parent 10:1 handle 30: $LEAF"
        DESC="tbf gate (open: 10gbit burst 64000) -> $LEAF";;
  plug) [[ "${NETCAP_PLUG_BYTES:-}" =~ ^(30280|1514000)$ ]] || { echo "NETCAP_LEAF=plug needs NETCAP_PLUG_BYTES=30280 or 1514000"; exit 1; }
        [ $# -eq 0 ] || { echo "NETCAP_LEAF=plug takes no queue argument (got: $*)"; exit 1; }
        LEAFCMD="tc qdisc add dev \$IF parent 1:10 handle 10: plug limit $NETCAP_PLUG_BYTES && tc qdisc change dev \$IF parent 1:10 handle 10: plug release_indefinite"
        DESC="plug FIFO limit $NETCAP_PLUG_BYTES B (released)";;
  *)    echo "NETCAP_LEAF must be unset, gate or plug"; exit 1;;
esac
H "IF=\$(ip -o -4 route show to default | awk '{print \$5}')
case '$A' in
  off)  tc qdisc del dev \$IF root 2>/dev/null; echo 'cap removed';;
  show) ;;
  *)    tc qdisc del dev \$IF root 2>/dev/null
        # N2 condition: NETCAP_NETEM (e.g. 'delay 5ms 2ms distribution normal') puts a netem qdisc at the ROOT (limit 100000 packets, so
        # packets waiting out the delay are never dropped by it) and hangs the htb + queue chain below it. The delay is therefore applied
        # first and the bottleneck queue keeps its declared size.
        if [ -n '${NETCAP_NETEM:-}' ]; then tc qdisc add dev \$IF root handle 5: netem ${NETCAP_NETEM:-} limit 100000 && HP='parent 5:1 handle 1:'; else HP='root handle 1:'; fi
        if tc qdisc add dev \$IF \$HP htb default 20 &&
           tc class add dev \$IF parent 1: classid 1:1 htb rate 10gbit &&
           tc class add dev \$IF parent 1:1 classid 1:10 htb rate ${A}mbit ceil ${A}mbit ${NETCAP_BURST:+burst $NETCAP_BURST cburst $NETCAP_BURST} &&
           tc class add dev \$IF parent 1:1 classid 1:20 htb rate 9gbit ceil 10gbit &&
           tc filter add dev \$IF parent 1: protocol ip prio 1 u32 match ip protocol 17 0xff match ip dport 6784 0xffff flowid 1:10 &&
           tc filter add dev \$IF parent 1: protocol ip prio 1 u32 match ip protocol 17 0xff match ip dport 6783 0xffff flowid 1:10 &&
           $LEAFCMD
        then echo 'cap set: ${A} Mbit/s${NETCAP_BURST:+, burst $NETCAP_BURST B}, bottleneck queue: $DESC${NETCAP_NETEM:+, netem: $NETCAP_NETEM}'
        else tc qdisc del dev \$IF root 2>/dev/null; echo 'FAILED to set the cap - NO cap is active'; exit 1; fi;;
esac
tc -s qdisc show dev \$IF | grep -A2 'parent 1:10' | head -3" 2>&1 | grep -v "quantum of class"
