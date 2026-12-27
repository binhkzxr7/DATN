#!/usr/bin/env bash
# Cloud Shell: safely test Client bond0 manual switchover to Leaf2, Web stays on Leaf2.
# Leaves prior baseline unchanged on normal exit; runtime-only temporary rules.
set -Eeuo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="$HOME/test-client-bond-switchover-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1

remote() {
  local vm="$1" payload="$2" encoded
  encoded="$(printf '%s' "$payload" | base64 | tr -d '\n')"
  echo "--- $vm ---"
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet \
    --command="printf '%s' '$encoded' | base64 -d | sudo bash"
}

check_http() {
  remote vm-client 'set -euo pipefail
    code=$(curl --noproxy "*" --interface 192.168.200.11 --connect-timeout 4 --max-time 8 -sS -o /dev/null -w "%{http_code}" http://192.168.200.12:8080/)
    echo "HTTP_STATUS=$code"
    test "$code" = 200'
}

precheck_client='set -euo pipefail
  test "$(cat /sys/class/net/bond0/bonding/mode | cut -d" " -f1)" = active-backup
  test "$(cat /sys/class/net/bond0/bonding/active_slave)" = vx-client
  grep -q "192.168.200.11/24" <(ip -4 -o addr show dev bond0)
  ip link show dev vx-client-bak >/dev/null
  echo "PASS: Client bond primary=Leaf1, backup=Leaf2"'

precheck_leaf='set -euo pipefail
  test "$(ovs-vsctl get Controller br-sdn is_connected)" = true
  P=$(ovs-vsctl get Interface vx-web ofport)
  B=$(ovs-vsctl get Interface vx-client-bak ofport)
  [[ "$P" =~ ^[1-9][0-9]*$ && "$B" =~ ^[1-9][0-9]*$ ]]
  if ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep -q "cookie=0x6e01,"; then
    echo "ABORT: cookie 0x6e01 already exists on Leaf2" >&2
    exit 1
  fi
  echo "PASS: Leaf2 vx-web=$P vx-client-bak=$B"'

add_flow='set -euo pipefail
  BR=br-sdn
  WEB=$(ovs-vsctl get Interface vx-web ofport)
  BK=$(ovs-vsctl get Interface vx-client-bak ofport)
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6e01,priority=490,arp,in_port=$WEB,arp_tpa=192.168.200.11,actions=output:$BK"
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6e01,priority=490,ip,in_port=$WEB,nw_dst=192.168.200.11,actions=output:$BK"
  echo "TEMP: Leaf2 Web -> backup Client flows installed"
  ovs-ofctl -O OpenFlow13 dump-flows "$BR" | grep "cookie=0x6e01,"'

switch_backup='set -euo pipefail
  echo vx-client-bak > /sys/class/net/bond0/bonding/active_slave
  sleep 1
  ACTIVE=$(cat /sys/class/net/bond0/bonding/active_slave)
  echo "ACTIVE_SLAVE=$ACTIVE"
  test "$ACTIVE" = vx-client-bak'

restore_client='set -euo pipefail
  if test -f /sys/class/net/bond0/bonding/active_slave; then
    echo vx-client > /sys/class/net/bond0/bonding/active_slave
    sleep 1
    echo "RESTORED_ACTIVE=$(cat /sys/class/net/bond0/bonding/active_slave)"
    test "$(cat /sys/class/net/bond0/bonding/active_slave)" = vx-client
  else
    echo "ERROR: bond0 missing" >&2; exit 1
  fi'

remove_flows='set -euo pipefail
  ovs-ofctl -O OpenFlow13 del-flows br-sdn "cookie=0x6e01/-1"
  if ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep -q "cookie=0x6e01,"; then
    echo "ERROR: temporary flows not removed" >&2; exit 1
  fi
  echo "TEMP: Leaf2 test flows removed"'

CLEANUP_REQUIRED=0
cleanup() {
  local rc=$?
  trap - EXIT
  if (( CLEANUP_REQUIRED )); then
    echo '=== CLEANUP: restore Client primary first ==='
    remote vm-client "$restore_client" || { echo 'CRITICAL: Manual Client restore required!'; rc=1; }
    echo '=== CLEANUP: remove only temporary cookie 0x6e01 ==='
    remote vm-leaf2 "$remove_flows" || { echo 'CRITICAL: Manual deletion of cookie 0x6e01 required!'; rc=1; }
    echo '=== VERIFY baseline HTTP ==='
    check_http || { echo 'CRITICAL: Baseline HTTP not restored!'; rc=1; }
  fi
  echo "Log: $LOG"
  exit "$rc"
}
trap cleanup EXIT

echo '=== PRECHECK baseline ==='
remote vm-client "$precheck_client"
remote vm-leaf2 "$precheck_leaf"
check_http

echo '=== INSTALL TEMPORARY RETURN-PATH FLOWS ==='
CLEANUP_REQUIRED=1
remote vm-leaf2 "$add_flow"

echo '=== MANUALLY SWITCH CLIENT TO LEAF2 ==='
remote vm-client "$switch_backup"

echo '=== VERIFY HTTP VIA LEAF2 (Client and Web same Leaf) ==='
PASS=0
for i in 1 2 3 4 5; do
  if check_http; then PASS=1; break; fi
  sleep 2
done
if (( ! PASS )); then
  echo 'FAILED: Client backup-path HTTP; cleanup will restore primary'
  exit 1
fi

echo 'PASS: MANUAL CLIENT SWITCHOVER LEAF1 -> LEAF2 AND HTTP 200'
echo 'The script now restores Client primary and removes test flows.'
