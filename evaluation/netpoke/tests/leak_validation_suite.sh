#!/bin/bash
# Leak validation matrix on ONE node (run as root, with NO series running):  sudo bash leak_validation_suite.sh   -> prints one RESULT line per run
cd "$(dirname "$0")"
run(){ bash ./topo_leak.sh >/dev/null 2>&1; env "$@" python3 leak_validation.py 2>&1 | grep -E "^RESULT|NOT AVAILABLE|^VERDICT" || echo "RESULT-FAILED $*"; }
for p in constant poisson bursty ramp; do for h in 0 1; do for s in 1 2 3; do run PATTERN=$p HOLD=$h SEED=$s PAUSE_MS=50 CYCLES=40; done; done; done
for p in constant bursty; do run PATTERN=$p HOLD=1 PAUSE_MS=200 CYCLES=20; done
# known-answer runs: two equal senders, only one is stopped, so the true leak is 50% (HOLD=0)
for p in constant poisson bursty ramp; do for s in 1 2 3; do run PATTERN=$p HOLD=0 NSEND=2 PAUSE_N=1 SEED=$s PAUSE_MS=50 CYCLES=40; done; done
