#!/bin/bash
# Compatibility test (analysis plan section 9, supervisor point 8): what does NetPoke's plug install do to a pod that ALREADY has a root qdisc?
# Prediction from reading net_hold.c (to be confirmed or refuted by this test): plug_delete() only removes a root qdisc whose handle is 1:0 and its
# result is ignored; plug_add() uses CREATE|EXCL, so a different pre-existing root should make the install fail (EEXIST) and poker should print
# "NetPoke init failed; continuing without egress hold", i.e. the run silently degrades to freeze-only.
# Runs in namespace 'tools' (never the default namespace: run.sh waits for ALL default-namespace pods to vanish). Records nothing in the series.
# Run ONLY when no series is running (it would perturb measured runs on worker2).
#   compat_test.sh            -> ~/results/compat_test_<time>.txt
NS=tools; K="$HOME/kit/control"; OUT="$HOME/results/compat_test_$(date +%H%M).txt"
kubectl get ns $NS >/dev/null 2>&1 || kubectl create ns $NS >/dev/null
# the service image and poker path come from the real arm yamls (same image, same binary)
IMG=$(grep -m1 "image:" "$HOME/slowpoke/evaluation/mutex/yamls-hold/service2.yaml" | awk '{print $2}' | tr -d '"')
echo "image: $IMG" | tee "$OUT"
MODE=truth "$K/manual_point.sh" yamls-hold 800 > /tmp/ct_deploy.txt 2>&1 || { echo "deploy failed"; tail -5 /tmp/ct_deploy.txt; exit 1; }
POKER=$(kubectl exec deploy/service2 -- sh -c 'tr "\0" " " </proc/1/cmdline' | awk '{print $1}'); echo "poker binary: $POKER" | tee -a "$OUT"
kubectl delete deployment service1 service2 --ignore-not-found --grace-period=1 >/dev/null 2>&1
declare -A SETUP=(
 [none]=":"
 [tbf]="tc qdisc add dev eth0 root tbf rate 100mbit burst 32kb latency 50ms"
 [htb_handle1]="tc qdisc add dev eth0 root handle 1: htb default 10 && tc class add dev eth0 parent 1: classid 1:10 htb rate 100mbit"
 [htb_handle2]="tc qdisc add dev eth0 root handle 2: htb default 10 && tc class add dev eth0 parent 2: classid 2:10 htb rate 100mbit"
 [fq_codel]="tc qdisc add dev eth0 root fq_codel"
 [netem]="tc qdisc add dev eth0 root netem delay 1ms")
for c in none tbf htb_handle1 htb_handle2 fq_codel netem; do
  kubectl -n $NS delete pod compat-test --ignore-not-found --grace-period=1 >/dev/null 2>&1
  kubectl -n $NS apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: compat-test}
spec:
  nodeName: worker2
  containers:
  - name: c
    image: $IMG
    command: ["sleep", "infinity"]
    securityContext: {capabilities: {add: [NET_ADMIN]}}
YAML
  kubectl -n $NS wait --for=condition=Ready pod/compat-test --timeout=120s >/dev/null || { echo "pod not ready for case $c" | tee -a "$OUT"; continue; }
  { echo "=== case: pre-existing root = $c   (${SETUP[$c]})"
    kubectl -n $NS exec compat-test -- sh -c "which tc >/dev/null || echo 'NO tc IN IMAGE'; ${SETUP[$c]}; echo '--- before poker:'; tc qdisc show dev eth0
      (SLOWPOKE_NETPOKE=1 SLOWPOKE_NET_IFACE=eth0 $POKER sleep 6 > /tmp/p.out 2>&1 &); sleep 3; echo '--- while poker runs:'; tc qdisc show dev eth0
      sleep 5; echo '--- after poker exits:'; tc qdisc show dev eth0; echo '--- poker output (netpoke lines):'; grep -i 'netpoke\|fifo' /tmp/p.out | head -6" 2>&1
  } | tee -a "$OUT"
done
kubectl -n $NS delete pod compat-test --ignore-not-found --grace-period=1 >/dev/null 2>&1
echo "saved $OUT"
