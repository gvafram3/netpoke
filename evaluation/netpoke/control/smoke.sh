#!/bin/bash
# Per-session smoke test (~3 min, no measurement is recorded). Run it at the start of every cluster session, before any series:
#   ~/kit/control/smoke.sh
# It proves the plumbing the series relies on actually works TODAY: nodes, Weave baseline, helper pod on worker2, that a cap can be set,
# is seen, and is removed again, and that the watchdog itself runs. Any FAIL: fix it before starting anything.
fail=0; ok(){ echo "  OK   $*"; }; bad(){ echo "  FAIL $*"; fail=1; }
K="$HOME/kit/control"
echo "1. nodes";   [ "$(kubectl get nodes --no-headers | awk '$2=="Ready"' | wc -l)" -ge 4 ] && ok "4 nodes Ready" || bad "fewer than 4 nodes Ready"
echo "2. weave";   [ -s "$HOME/results/weave_baseline.txt" ] && ok "baseline file exists" || { "$K/watchdog.sh" baseline >/dev/null && ok "baseline recorded just now"; }
echo "3. watchdog pass"; "$K/watchdog.sh" once >/dev/null 2>&1 && ok "no hard problem" || bad "watchdog found a hard problem (see ~/results/STOP_FLAG)"
echo "4. helper pod on worker2"; source "$K/ctl_lib.sh"; ensure_hostshell && ok "helper pod ready" || bad "helper pod"
echo "5. cap set / seen / removed"
"$K/ctl_netcap.sh" 230 fq_codel >/dev/null 2>&1; [ "$("$K/ctl_netcap.sh" show 2>/dev/null | grep -c "parent 1:10")" -gt 0 ] && ok "cap visible" || bad "cap not visible after setting"
"$K/ctl_netcap.sh" off >/dev/null 2>&1;          [ "$("$K/ctl_netcap.sh" show 2>/dev/null | grep -c "parent 1:10")" -eq 0 ] && ok "cap removed" || bad "cap still present after 'off'"
echo "6. leftovers"; [ -f "$HOME/results/STOP_FLAG" ] && bad "STOP_FLAG still present: read it, then delete it by hand once understood" || ok "no stop flag"
[ $fail -eq 0 ] && echo "SMOKE TEST PASSED" || { echo "SMOKE TEST FAILED"; exit 1; }
