#!/usr/bin/env bash
# Manual Web bond switchover: Leaf2 -> Leaf1, with cleanup.
# Run on Google Cloud Shell. Never intentionally shuts down a VM.
set -Eeuo pipefail
PROJECT="project-d0227366-e7f0-4e39-b78"
ZONE="asia-southeast1-a"
COOKIE="0x6e03"
LOG="$HOME/test-web-bond-switchover-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1

ssh_run() {
  local vm="$1" payload="$2"
  echo "--- $vm ---"
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet \
    --command="sudo bash -c $(printf '%q' "$payload")"
}

http_check() {
  ssh_run vm-client 'set -e
    code=$(curl --noproxy "*" --interface 192.168.200.11 \
      --connect-timeout 4 --max-time 8 --silent --output /dev/null \
      --write-out "%{http_code}" http://192.168.200.12:8080/)
    echo "HTTP_STATUS=$code"
    test "$code" = 200'
}

cleanup() {
  local initial_rc=$?
  trap - EXIT INT TERM
  echo '=== CLEANUP: restore Web active slave to vx-web ==='
  if ssh_run vm-web 'set -e
    if test -d /sys/class/net/bond0/bonding; then
      echo vx-web > /sys/class/net/bond0/bonding/active_slave
      ip neigh flush dev bond0 || true
      echo "RESTORED_ACTIVE=$(cat /sys/class/net/bond0/bonding/active_slave)"
    fi'; then :; else echo 'WARNING: Web bond restore failed; inspect vm-web'; initial_rc=1; fi
  echo '=== CLEANUP: delete ONLY test cookie 0x6e03 ==='
  if ssh_run vm-leaf1 "ovs-ofctl -O OpenFlow13 del-flows br-sdn 'cookie=$COOKIE/-1'"; then :; else echo 'WARNING: temporary flow removal failed'; initial_rc=1; fi
  echo '=== CHECK: baseline HTTP ==='
  if http_check; then echo 'PASS: baseline HTTP after cleanup'; else echo 'WARNING: HTTP not restored; investigate immediately'; initial_rc=1; fi
  echo "Log: $LOG"
  exit "$initial_rc"
}

# Baseline checks, without touching existing state.
echo '=== PRECHECK ==='
ssh_run vm-client 'set -e
  test -d /sys/class/net/bond0/bonding
  test "$(cat /sys/class/net/bond0/bonding/active_slave)" = vx-client
  ip -4 addr show dev bond0 | grep -q 192.168.200.11/24
  echo "PASS: Client remains on Leaf1"'
ssh_run vm-web 'set -e
  test -d /sys/class/net/bond0/bonding
  test "$(cat /sys/class/net/bond0/bonding/active_slave)" = vx-web
  grep -q "Bonding Mode: fault-tolerance (active-backup)" /proc/net/bonding/bond0
  grep -q "Slave Interface: vx-web-bak" /proc/net/bonding/bond0
  ip -4 addr show dev bond0 | grep -q 192.168.200.12/24
  echo "PASS: Web currently on Leaf2, backup slave exists"'
ssh_run vm-leaf1 "set -e
  C=\$(ovs-vsctl get Interface vx-client ofport)
  W=\$(ovs-vsctl get Interface vx-web-bak ofport)
  [[ \$C =~ ^[1-9][0-9]*\$ && \$W =~ ^[1-9][0-9]*\$ ]]
  echo \"PORTS: vx-client=\$C vx-web-bak=\$W\"
  if ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep -q 'cookie=$COOKIE,'; then
    echo 'ERROR: cookie $COOKIE already exists. Will not overwrite it.' >&2
    exit 1
  fi"
http_check

# Establish automatic cleanup BEFORE making modifications.
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo '=== INSTALL 4 TEMPORARY DIRECT HOST-ACCESS FLOWS ON LEAF1 ==='
ssh_run vm-leaf1 "set -e
  BR=br-sdn
  C=\$(ovs-vsctl get Interface vx-client ofport)
  W=\$(ovs-vsctl get Interface vx-web-bak ofport)
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" \
    'cookie=$COOKIE,priority=490,arp,in_port='\"\$C\"',arp_tpa=192.168.200.12,actions=output:'\"\$W\"
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" \
    'cookie=$COOKIE,priority=490,ip,in_port='\"\$C\"',nw_dst=192.168.200.12,actions=output:'\"\$W\"
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" \
    'cookie=$COOKIE,priority=490,arp,in_port='\"\$W\"',arp_tpa=192.168.200.11,actions=output:'\"\$C\"
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" \
    'cookie=$COOKIE,priority=490,ip,in_port='\"\$W\"',nw_dst=192.168.200.11,actions=output:'\"\$C\"
  count=\$(ovs-ofctl -O OpenFlow13 dump-flows \"\$BR\" | grep -c 'cookie=$COOKIE,')
  echo \"TEMP_FLOW_COUNT=\$count\"
  test \"\$count\" -eq 4"

echo '=== SWITCH WEB BOND TO LEAF1 ==='
ssh_run vm-web 'set -e
  echo vx-web-bak > /sys/class/net/bond0/bonding/active_slave
  ip neigh flush dev bond0 || true
  echo "ACTIVE_SLAVE=$(cat /sys/class/net/bond0/bonding/active_slave)"
  test "$(cat /sys/class/net/bond0/bonding/active_slave)" = vx-web-bak
  systemctl is-active --quiet sdn-web.service'

echo '=== VERIFY CLIENT -> WEB HTTP VIA LEAF1 ==='
SUCCESS=0
for i in 1 2 3 4 5; do
  if http_check; then SUCCESS=1; break; fi
  echo "Attempt $i failed; retrying..."
  sleep 2
done
if test "$SUCCESS" -ne 1; then
  echo 'FAILED: Web backup-path HTTP; cleanup will restore primary'
  exit 1
fi

echo '=== TEST FLOW COUNTERS ==='
ssh_run vm-leaf1 "ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep 'cookie=$COOKIE,'"
echo 'PASS: MANUAL WEB SWITCHOVER LEAF2 -> LEAF1, HTTP 200'
# EXIT trap restores primary, removes test flows, verifies baseline.
