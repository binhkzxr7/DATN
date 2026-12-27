#!/usr/bin/env bash
# Read-only checkpoint before any active-backup bond or production flow changes.
set -uo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="$HOME/leaf-ha-ready-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1
FAILED=0
ssh_vm() {
  local vm="$1" body="$2" encoded
  encoded="$(printf '%s' "$body" | base64 | tr -d '\n')"
  echo "===== ${vm} ====="
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command="printf '%s' '$encoded' | base64 -d | sudo bash"
}
check() {
  local vm="$1" body="$2"
  if ssh_vm "$vm" "$body"; then echo "PASS: $vm"; else echo "FAIL: $vm"; FAILED=1; fi
}
check vm-client '
set -e
ip -d link show vx-client >/dev/null
ip -d link show vx-client-bak >/dev/null
ip -4 addr show vx-client | grep -q "192.168.200.11/24"
! ip -4 addr show vx-client-bak | grep -q "192.168.200.11/"
ip -d link show vx-client | grep -q "vxlan id 2001 remote 10.10.0.21"
ip -d link show vx-client-bak | grep -q "vxlan id 2101 remote 10.10.0.22"
if ip link show bond0 >/dev/null 2>&1; then echo "WARN: bond0 already exists"; fi
ip route get 192.168.200.251 from 192.168.200.11
ip route get 192.168.200.252 from 192.168.200.11
code=$(curl --noproxy "*" --interface 192.168.200.11 --connect-timeout 5 --max-time 12 -sS -o /dev/null -w "%{http_code}" http://192.168.200.12:8080/)
echo "CLIENT_WEB_HTTP=$code"
test "$code" = 200
'
check vm-web '
set -e
ip -d link show vx-web >/dev/null
ip -d link show vx-web-bak >/dev/null
ip -4 addr show vx-web | grep -q "192.168.200.12/24"
! ip -4 addr show vx-web-bak | grep -q "192.168.200.12/"
ip -d link show vx-web | grep -q "vxlan id 2002 remote 10.10.0.22"
ip -d link show vx-web-bak | grep -q "vxlan id 2102 remote 10.10.0.21"
if ip link show bond0 >/dev/null 2>&1; then echo "WARN: bond0 already exists"; fi
ip route get 192.168.200.251 from 192.168.200.12
ip route get 192.168.200.252 from 192.168.200.12
systemctl is-active sdn-web.service
'
check vm-leaf1 '
set -e
ovs-vsctl get Controller br-sdn is_connected | grep -qx true
for name in vx-client vx-web-bak vx-spine1 vx-spine2; do
  p=$(ovs-vsctl get Interface "$name" ofport)
  [[ "$p" =~ ^[1-9][0-9]*$ ]]
  echo "$name ofport=$p"
done
ip -4 addr show br-sdn | grep -q "192.168.200.251/32"
flows=$(ovs-ofctl -O OpenFlow13 dump-flows br-sdn)
for cookie in 0x5001 0x5003 0x6b01 0x6c01; do
  printf "%s\n" "$flows" | grep -q "cookie=$cookie,"
  echo "$cookie: $(printf "%s\n" "$flows" | grep -c "cookie=$cookie,") flows"
done
ovs-ofctl -O OpenFlow13 dump-groups br-sdn | grep -q "group_id=20"
'
check vm-leaf2 '
set -e
ovs-vsctl get Controller br-sdn is_connected | grep -qx true
for name in vx-web vx-client-bak vx-spine1 vx-spine2; do
  p=$(ovs-vsctl get Interface "$name" ofport)
  [[ "$p" =~ ^[1-9][0-9]*$ ]]
  echo "$name ofport=$p"
done
ip -4 addr show br-sdn | grep -q "192.168.200.252/32"
flows=$(ovs-ofctl -O OpenFlow13 dump-flows br-sdn)
for cookie in 0x5002 0x6b01 0x6c01; do
  printf "%s\n" "$flows" | grep -q "cookie=$cookie,"
  echo "$cookie: $(printf "%s\n" "$flows" | grep -c "cookie=$cookie,") flows"
done
ovs-ofctl -O OpenFlow13 dump-groups br-sdn | grep -q "group_id=20"
'
if ((FAILED)); then
 echo "RESULT: NOT READY FOR BONDING — inspect failed VM(s)"
 exit 1
else
 echo "RESULT: BASELINE / HA-STAGING CHECK PASSED (NOT A FAILOVER TEST)"
fi
echo "Log: $LOG"
