#!/bin/bash
# Amendment 3, step P0 (rerun after the drop-counting fix): two-point hold bake-off on one Linux machine. Run as root, nothing else running.
#   sudo bash gate_suite.sh   -> one RESULT line per run (about 30 min)
# Rule (iv) is judged on the REAL bottleneck loss: drops of the queue that holds the data (leaf), as a share of packets offered to it,
# mean of 3 seeds per queue, two-point hold (AB) compared with the pod-only hold (A).
cd "$(dirname "$0")"
command -v ethtool >/dev/null || apt-get install -y -qq ethtool >/dev/null
run(){ env "$@" python3 gate_test.py 2>&1 | grep -E "^RESULT|^bottleneck layers|FAILED|TOGGLE" || echo "RESULT-FAILED $*"; }
for Q in "pfifo limit 1000" "pfifo limit 20" "fq_codel"; do
  run MECH=none HOLD=0 QUEUE="$Q"                                       # size of the problem
  for s in 1 2 3; do
    run MECH=none HOLD=A QUEUE="$Q" SEED=$s                             # today's NetPoke
    run MECH=tbfgate HOLD=AB QUEUE="$Q" SEED=$s                         # two-point hold, gate keeps the declared queue
  done
done
for s in 1 2 3; do
  run MECH=plugleaf HOLD=AB QBYTES=1514000 SEED=$s                      # byte-FIFO stand-in for pfifo 1000
  run MECH=plugleaf HOLD=AB QBYTES=30280 SEED=$s                        # ... and for pfifo 20
done
echo "--- kernel messages"; dmesg | grep -iE "tbf|htb|non-work" | tail -5; uname -r
