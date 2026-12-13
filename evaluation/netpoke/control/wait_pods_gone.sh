#!/bin/bash
# P3 attempt 3: wait until NO service1/service2 pod exists (after every arm and every capture session, and as a guard before each arm),
# so that no pod of one session can be filed into the next one (P3 attempt 2 stopped on exactly that). The deletes use the default
# 30 s grace and service2 does not exit on SIGTERM, so a deleted pod lingers about 30 s.
#   wait_pods_gone.sh TIMEOUT_S CONTEXT
# Exit 0: none left (prints the time). Exit 1, loudly: pods still present after TIMEOUT_S, or kubectl could not list the pods.
T="${1:?timeout seconds}"; CTX="${2:?context}"
list(){ timeout 30 kubectl get pod -o name 2>/dev/null; }
all=$(list) || { echo "[wait_pods_gone] FAILED ($CTX): kubectl could not list the pods"; exit 1; }
pods=$(echo "$all" | grep -E '^pod/service[12]-')
if [ -n "$pods" ]; then
    echo "[wait_pods_gone] $CTX: waiting up to ${T}s for $(echo $pods | sed 's#pod/##g') ($(date -u +%T))"
    timeout $((T + 10)) kubectl wait --for=delete $pods --timeout="${T}s" > /dev/null 2>&1   # verified below, not by its exit code
fi
all=$(list) || { echo "[wait_pods_gone] FAILED ($CTX): kubectl could not list the pods"; exit 1; }
left=$(echo "$all" | grep -E '^pod/service[12]-')
[ -n "$left" ] && { echo "[wait_pods_gone] FAILED ($CTX): still present after ${T}s: $(echo $left | sed 's#pod/##g')"; exit 1; }
echo "[wait_pods_gone] $CTX: no service1/service2 pod left ($(date -u +%T))"; exit 0
