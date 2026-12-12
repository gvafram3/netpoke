#!/bin/bash
# Amendment 3, step P0: two-point hold bake-off on one Linux machine (run as root, nothing else running). About 15-20 min.
#   sudo bash gate_suite.sh   -> one RESULT line per run, then the tc/kernel facts the choice depends on
cd "$(dirname "$0")"
command -v ethtool >/dev/null || apt-get install -y -qq ethtool >/dev/null
run(){ env "$@" python3 gate_test.py 2>&1 | grep -E "^RESULT|FAILED|TOGGLE" || echo "RESULT-FAILED $*"; }
for Q in "pfifo limit 1000" "pfifo limit 20" "fq_codel"; do
  run MECH=none HOLD=0 QUEUE="$Q"          # size of the problem
  run MECH=none HOLD=A QUEUE="$Q"          # today's NetPoke
  run MECH=tbfgate HOLD=AB QUEUE="$Q"      # two-point hold, gate keeps the declared queue
done
run MECH=plugleaf HOLD=AB QBYTES=1514000   # two-point hold, byte-FIFO stand-in for pfifo 1000
run MECH=plugleaf HOLD=AB QBYTES=30280     # ... and for pfifo 20
for s in 2 3; do run MECH=tbfgate HOLD=AB QUEUE="fq_codel" SEED=$s; run MECH=none HOLD=A QUEUE="fq_codel" SEED=$s; done
echo "--- kernel messages from the gate (tbf max_size / htb non-work-conserving warnings)"; dmesg | grep -iE "tbf|htb|non-work" | tail -5
uname -r
