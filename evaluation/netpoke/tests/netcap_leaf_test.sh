#!/bin/bash
# Spare-machine test of ctl_netcap.sh NETCAP_LEAF (Amendment 3, P2 preparation). Run as a normal user with sudo:
#   bash netcap_leaf_test.sh NEW_ctl_netcap.sh OLD_ctl_netcap.sh NODED_BINARY
# Everything happens inside two private network namespaces (nctest -> ncpeer), never on the machine's own NIC. The cap script is
# run unchanged; only ctl_lib.sh is replaced by a stand-in whose H() runs the command inside netns nctest instead of on worker2.
# Tests: T1 unset = byte-identical tc structure and text to the old script (4 variants); T2 gate; T3 plug 30280 and 1514000;
# T4 gate under N2 netem; T5 refusals; T6 off/show with the variables set. For T2-T4: traffic flows through the leaf, and the
# node helper finds the leaf, closes and reopens it (H/R), and the leaf is identical afterwards.
NEW="$(readlink -f "${1:?new}")"; OLD="$(readlink -f "${2:?old}")"; NODED="$(readlink -f "${3:?noded}")"
PASS=0; FAIL=0; ok(){ echo "PASS $*"; PASS=$((PASS+1)); }; bad(){ echo "FAIL $*"; FAIL=$((FAIL+1)); }
LIB=~/kit/control/ctl_lib.sh
if [ -e "$LIB" ] && ! grep -q "netcap_leaf_test stand-in" "$LIB"; then echo "refusing: a real $LIB exists here"; exit 2; fi
mkdir -p ~/kit/control
cat > "$LIB" <<'EOF'
# netcap_leaf_test stand-in: run the cap script's host commands inside netns nctest
ensure_hostshell(){ :; }
H(){ sudo ip netns exec nctest bash -c "$1"; }
EOF
NS(){ sudo ip netns exec nctest "$@"; }
setup(){
  sudo ip netns del nctest 2>/dev/null; sudo ip netns del ncpeer 2>/dev/null
  sudo ip netns add nctest; sudo ip netns add ncpeer
  sudo ip link add nc0 netns nctest type veth peer name nc1 netns ncpeer
  NS ip addr add 10.77.0.1/24 dev nc0; NS ip link set nc0 up; NS ip link set lo up
  sudo ip netns exec ncpeer ip addr add 10.77.0.2/24 dev nc1; sudo ip netns exec ncpeer ip link set nc1 up
  NS ip route add default via 10.77.0.2 dev nc0
}
struct(){ NS tc qdisc show dev nc0; NS tc class show dev nc0; NS tc filter show dev nc0; }
leafline(){ NS tc qdisc show dev nc0 | grep -E "parent 1:10|parent 10:1"; }
leafsent(){ NS tc -s qdisc show dev nc0 | grep -A1 "parent 1:10 " | awk '/Sent/{print $2}'; }
udp(){ NS python3 -c "
import socket,time
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); t=time.time()
while time.time()-t<0.5: s.sendto(b'x'*1200,('10.77.0.2',6784))"; }
SOCK=/run/netpoke-nctest.sock
cat > /tmp/nctest_hr.py <<'PYEOF'
# H (hold) then R (release) through the node helper's socket; prove the hold with traffic, since tc does not show a plug's state
import socket, subprocess, re, sys, time
SOCK = sys.argv[1]
tcs = lambda: subprocess.run(['ip','netns','exec','nctest','tc','-s','qdisc','show','dev','nc0'], capture_output=True, text=True).stdout
def leaf(o):   # (bytes sent, backlog bytes) of the qdisc under 1:10
    m = re.search(r'qdisc \w+ 10: parent 1:10 [^\n]*\n\s*Sent (\d+) bytes[^\n]*\n\s*backlog (\d+)b', o)
    if not m: print('UNPARSED tc output:\n' + o); sys.exit(3)
    return int(m.group(1)), int(m.group(2))
def send():
    code = "import socket\ns=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)\nfor i in range(20): s.sendto(b'x'*1200,('10.77.0.2',6784))"
    subprocess.run(['ip','netns','exec','nctest','python3','-c',code])
s = socket.socket(socket.AF_UNIX); s.connect(SOCK)
s.send(b'H'); assert s.recv(1) == b'K'
o = tcs(); print('closed-line', [l for l in o.splitlines() if 'parent 1:10' in l][0])
a = leaf(o); send(); time.sleep(0.2); b = leaf(tcs())
s.send(b'R'); assert s.recv(1) == b'K'
time.sleep(0.2); c = leaf(tcs())
print('while held: sent %d->%d backlog %d->%d; after release: sent %d backlog %d' % (a[0], b[0], a[1], b[1], c[0], c[1]))
held = b[1] > a[1] and (b[0] - a[0]) <= 1300     # packets wait in the leaf; at most one may leave a tbf gate per hold
drained = c[1] == 0 and c[0] > b[0]
print('HELD_OK' if held else 'HELD_BAD', 'DRAIN_OK' if drained else 'DRAIN_BAD')
PYEOF
helper_cycle(){   # $1 mode: start the helper, H then R with traffic, check the leaf held and drained and is identical afterwards
  local mode=$1 before after log=/tmp/nctest_noded_$mode.$(date +%s%N).log
  before=$(leafline)
  sudo rm -f $SOCK; sudo ip netns exec nctest "$NODED" --dev nc0 --mode $mode --sock $SOCK --log $log & local hp=$!
  for i in $(seq 50); do sudo grep -q " ready " $log 2>/dev/null && break; sleep 0.1; done
  sudo python3 /tmp/nctest_hr.py $SOCK > /tmp/nctest_closed.txt 2>&1; local rc=$?
  sudo kill -TERM $hp; wait $hp 2>/dev/null
  after=$(leafline)
  echo "   helper log: $(sudo grep -E ' start | B closed | B open ' $log | sed 's/^noded: uptime_s=[0-9.]* //' | tr '\n' '|')"
  echo "   $(grep -o 'closed-line.*' /tmp/nctest_closed.txt)"; echo "   $(grep 'while held' /tmp/nctest_closed.txt)"
  [ $rc = 0 ] && [ "$before" = "$after" ] && grep -q "HELD_OK DRAIN_OK" /tmp/nctest_closed.txt \
     && ok "$mode: helper found the leaf; while held packets waited in it and none passed; after release they drained; leaf identical after the helper exits" \
     || { bad "$mode: helper cycle (rc=$rc) before=[$before] after=[$after]"; cat /tmp/nctest_closed.txt; }
}

echo "== T1 unset NETCAP_LEAF: new script = old script (structure and printed text)"
for v in "175 fq_codel" "175 pfifo limit 20" "B 230 pfifo limit 1000" "N 230 fq_codel"; do
  set -- $v; envs=""; [ "$1" = B ] && { envs="NETCAP_BURST=64000"; shift; }; [ "$1" = N ] && { envs="NETCAP_BURST=64000 NETCAP_NETEM='delay 5ms 2ms distribution normal'"; shift; }
  setup; o1=$(eval env $envs bash "$OLD" "$@" 2>&1); s1=$(struct)
  setup; o2=$(eval env $envs bash "$NEW" "$@" 2>&1); s2=$(struct)
  [ "$o1" = "$o2" ] && [ "$s1" = "$s2" ] && ok "unset, '$envs $*': identical ($(echo "$o2" | head -1))" || { bad "unset '$v' differs"; diff <(echo "$o1"; echo "$s1") <(echo "$o2"; echo "$s2") | head; }
done

for a in show off; do
  setup; NETCAP_BURST=64000 bash "$OLD" 175 fq_codel >/dev/null 2>&1; o1=$(bash "$OLD" $a 2>&1); s1=$(struct)
  setup; NETCAP_BURST=64000 bash "$OLD" 175 fq_codel >/dev/null 2>&1; o2=$(bash "$NEW" $a 2>&1); s2=$(struct)
  [ "$o1" = "$o2" ] && [ "$s1" = "$s2" ] && ok "unset, '$a': identical output and result" || { bad "unset '$a' differs"; diff <(echo "$o1"; echo "$s1") <(echo "$o2"; echo "$s2") | head; }
done

echo "== T2 gate"
setup; out=$(NETCAP_BURST=64000 NETCAP_LEAF=gate bash "$NEW" 175 fq_codel 2>&1); echo "   $(echo "$out" | head -1)"
l=$(leafline); echo "$l" | sed 's/^/   /'
echo "$l" | grep -qE "qdisc tbf 10: parent 1:10 rate 10Gbit burst 6[34][0-9]{3}b limit 10Kb" && echo "$l" | grep -q "qdisc fq_codel 30: parent 10:1" \
  && ok "gate: tbf 10: (10Gbit, burst 64000 shown by tc as 63920b, limit 10240) under 1:10 with fq_codel 30: below" || bad "gate structure"
s0=$(leafsent); udp; s1=$(leafsent); [ "${s1:-0}" -gt "${s0:-0}" ] && ok "gate: UDP 6784 passes the open gate ($s0 -> $s1 bytes)" || bad "gate: no traffic ($s0 -> $s1)"
helper_cycle tbfgate

for B in 30280 1514000; do
  echo "== T3 plug $B"
  setup; out=$(NETCAP_BURST=64000 NETCAP_LEAF=plug NETCAP_PLUG_BYTES=$B bash "$NEW" 175 2>&1); echo "   $(echo "$out" | head -1)"
  l=$(leafline); echo "$l" | sed 's/^/   /'
  echo "$l" | grep -q "qdisc plug 10: parent 1:10" && ok "plug $B: plug 10: under 1:10" || bad "plug $B structure"
  s0=$(leafsent); udp; s1=$(leafsent); [ "${s1:-0}" -gt "${s0:-0}" ] && ok "plug $B: released, UDP 6784 passes ($s0 -> $s1 bytes)" || bad "plug $B: blocked ($s0 -> $s1)"
  q=$(NS tc -s qdisc show dev nc0 | grep -A2 "plug 10:" | grep -o "backlog [0-9]*b"); [ "$q" = "backlog 0b" ] && ok "plug $B: nothing stuck in the plug ($q)" || bad "plug $B: $q"
  helper_cycle plug
done

echo "== T4 gate under N2 netem"
setup; out=$(NETCAP_BURST=64000 NETCAP_NETEM='delay 5ms 2ms distribution normal' NETCAP_LEAF=gate bash "$NEW" 230 fq_codel 2>&1); echo "   $(echo "$out" | head -1)"
NS tc qdisc show dev nc0 | grep -q "qdisc netem 5: root" && leafline | grep -q "qdisc tbf 10: parent 1:10" && ok "N2 + gate: netem root, gate under 1:10" || bad "N2 + gate structure"
s0=$(leafsent); udp; s1=$(leafsent); [ "${s1:-0}" -gt "${s0:-0}" ] && ok "N2 + gate: traffic passes" || bad "N2 + gate: no traffic"
helper_cycle tbfgate

echo "== T5 refusals (each must exit 1 and leave the existing structure untouched)"
setup; NETCAP_LEAF=gate bash "$NEW" 175 fq_codel >/dev/null 2>&1; ref=$(struct)
for c in "NETCAP_LEAF=gate|175 pfifo limit 20" "NETCAP_LEAF=plug|175" "NETCAP_LEAF=plug NETCAP_PLUG_BYTES=5000|175" \
         "NETCAP_LEAF=plug NETCAP_PLUG_BYTES=30280|175 pfifo limit 20" "NETCAP_LEAF=bogus|175"; do
  e="${c%%|*}"; a="${c#*|}"; msg=$(eval env $e bash "$NEW" $a 2>&1); rc=$?
  [ $rc = 1 ] && [ "$(struct)" = "$ref" ] && ok "refused '$e $a': $msg" || bad "not refused '$e $a' (rc=$rc): $msg"
done

echo "== T6 off and show work with the variables set"
setup; NETCAP_LEAF=plug NETCAP_PLUG_BYTES=30280 bash "$NEW" 175 >/dev/null 2>&1
n=$(NETCAP_LEAF=plug bash "$NEW" show 2>&1 | grep -c "parent 1:10"); [ "$n" -ge 1 ] && ok "show with NETCAP_LEAF=plug and no bytes: works ($n line)" || bad "show"
o=$(NETCAP_LEAF=plug bash "$NEW" off 2>&1); [ "$(NS tc qdisc show dev nc0 | grep -c 'parent 1:10')" = 0 ] && ok "off with NETCAP_LEAF=plug: '$o', cap gone" || bad "off: $o"

sudo ip netns del nctest; sudo ip netns del ncpeer; sudo rm -f $SOCK
mv "$LIB" ~/kit/control/ctl_lib.sh.netcap_leaf_test_standin.$(date -u +%H%M%S)
echo "SUMMARY $PASS passed, $FAIL failed"
