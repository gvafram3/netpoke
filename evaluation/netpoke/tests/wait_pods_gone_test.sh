#!/bin/bash
# Known-answer test of control/wait_pods_gone.sh with a stand-in kubectl (PATH): no pods, pods that go during the wait, pods that stay
# (must fail loudly, exit 1), a kubectl that cannot list pods (exit 1), and the client pod alone (ignored, exit 0).
#   tests/wait_pods_gone_test.sh
S="$(cd "$(dirname "$0")/../control" && pwd)/wait_pods_gone.sh"; W=$(mktemp -d); mkdir "$W/bin"
cat > "$W/bin/kubectl" <<'K'
#!/bin/bash
# state file: one pod name per line; "FAIL" = listing fails. 'wait' empties it if MODE=go, else sleeps until its timeout (cut short)
st="$KSTATE"
case "$1" in
  get)  grep -qx FAIL "$st" && exit 1; sed 's#^#pod/#' "$st"; exit 0 ;;
  wait) [ "$MODE" = go ] && { grep -v '^service[12]-' "$st" > "$st.n"; mv "$st.n" "$st"; exit 0; }; sleep 1; exit 1 ;;
esac
K
chmod +x "$W/bin/kubectl"; export PATH="$W/bin:$PATH" KSTATE="$W/state"
pass=0; n=0
t(){ nm=$1; want=$2; MODE=$3; shift 3; printf "%s\n" "$@" > "$KSTATE"; n=$((n+1))
     MODE=$MODE "$S" 2 "test $nm" > "$W/$nm.out" 2>&1; got=$?
     [ $got = $want ] && { pass=$((pass+1)); r=PASS; } || r=FAIL; echo "$r $nm (exit $got, expected $want): $(tail -1 "$W/$nm.out")"; }
t none 0 go ubuntu-client-6866bb9595-zlv4j
t go_during_wait 0 go ubuntu-client-6866bb9595-zlv4j service2-76879c775c-smjvg service1-5d9c7b9c8d-abcde
t stays 1 stay ubuntu-client-6866bb9595-zlv4j service2-76879c775c-smjvg
t list_fails 1 go FAIL
echo "$pass/$n passed"; [ $pass = $n ]
