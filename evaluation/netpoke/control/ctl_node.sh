#!/bin/bash
# Run commands on ANY node's host from the control node through a privileged helper pod (namespace 'tools'), like ctl_lib.sh does for worker2.
#   source ctl_node.sh; NH worker1 'command'      NHPUT worker1 /host/path < localfile
NS=tools
ensure_node_shell(){   # ensure_node_shell worker1
  local n="$1" hp="hostshell-$1"
  kubectl get ns $NS >/dev/null 2>&1 || kubectl create ns $NS >/dev/null
  if ! kubectl -n $NS get pod "$hp" >/dev/null 2>&1; then
    kubectl -n $NS apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: $hp}
spec:
  nodeName: $n
  hostNetwork: true
  hostPID: true
  tolerations: [{operator: Exists}]
  containers:
  - name: s
    image: ubuntu:24.04
    command: ["sleep", "infinity"]
    securityContext: {privileged: true}
YAML
  fi
  kubectl -n $NS wait --for=condition=Ready pod/$hp --timeout=240s >/dev/null || { echo "helper pod on $n is not ready"; return 1; }
}
NH(){ kubectl -n $NS exec "hostshell-$1" -- nsenter -t 1 -m -u -i -n -p -- bash -c "$2"; }
NHPUT(){ kubectl -n $NS exec -i "hostshell-$1" -- nsenter -t 1 -m -u -i -n -p -- bash -c "cat > $2"; }
