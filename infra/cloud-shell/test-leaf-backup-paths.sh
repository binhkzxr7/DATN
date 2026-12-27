#!/usr/bin/env bash
# Temporary isolated forwarding test for backup Client/Web VXLAN paths.
# No bonding, no modification of 192.168.200.0/24 host addresses.
set -Eeuo pipefail
PROJECT="project-d0227366-e7f0-4e39-b78"
ZONE="asia-southeast1-a"
COOKIE="0x6a01"

remote() {
  local vm="$1" payload="$2"
  echo "=== ${vm} ==="
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet \
    --command="sudo bash -c $(printf '%q' "$payload")"
}

baseline() {
  echo "=== VERIFY EXISTING CLIENT-WEB HTTP ==="
  remote vm-client 'curl --fail --silent --show-error --noproxy "*" --interface 192.168.200.11 --connect-timeout 6 --max-time 12 -o /dev/null -w "EXISTING_HTTP=%{http_code}\n" http://192.168.200.12:8080/'
}

cleanup() {
  echo "=== CLEAN TEMPORARY TEST CONFIGURATION ==="
  local fail=0
  remote vm-client 'ip route del 192.168.201.12/32 dev vx-client-bak 2>/dev/null || true; ip addr del 192.168.201.11/32 dev vx-client-bak 2>/dev/null || true' || fail=1
  remote vm-web 'ip route del 192.168.201.11/32 dev vx-web-bak 2>/dev/null || true; ip addr del 192.168.201.12/32 dev vx-web-bak 2>/dev/null || true' || fail=1
  remote vm-leaf1 "ovs-ofctl -O OpenFlow13 del-flows br-sdn 'cookie=${COOKIE}/-1'" || fail=1
  remote vm-leaf2 "ovs-ofctl -O OpenFlow13 del-flows br-sdn 'cookie=${COOKIE}/-1'" || fail=1
  if ((fail)); then echo 'WARNING: Partial cleanup failure. Review temporary addresses, routes and cookie 0x6a01 flows.' >&2; fi
}

on_exit() {
  local rc="$1"
  trap - EXIT
  cleanup || true
  if ((rc==0)); then baseline || rc=1; fi
  if ((rc==0)); then echo 'PASS: BOTH BACKUP VXLAN PATHS VERIFIED; BASELINE HTTP OK';
  else echo "FAILED: TEST EXIT STATUS ${rc}; existing baseline should be checked" >&2; fi
  exit "$rc"
}
trap 'on_exit $?' EXIT

baseline
remote vm-client 'ip link show dev vx-client-bak >/dev/null && ! ip -4 addr show dev vx-client-bak | grep -q "192.168.200."'
remote vm-web 'ip link show dev vx-web-bak >/dev/null && ! ip -4 addr show dev vx-web-bak | grep -q "192.168.200."'
remote vm-leaf1 'test "$(ovs-vsctl get Controller br-sdn is_connected)" = true; test "$(ovs-vsctl get Interface vx-web-bak ofport)" -gt 0; ovs-ofctl -O OpenFlow13 dump-groups br-sdn | grep -q "group_id=20,"'
remote vm-leaf2 'test "$(ovs-vsctl get Controller br-sdn is_connected)" = true; test "$(ovs-vsctl get Interface vx-client-bak ofport)" -gt 0; ovs-ofctl -O OpenFlow13 dump-groups br-sdn | grep -q "group_id=20,"'

# 0x6a01 is reserved for this test. No production flow uses the temporary IPs.
remote vm-leaf1 "
set -eu
BR=br-sdn
BK=\$(ovs-vsctl get Interface vx-web-bak ofport)
S1=\$(ovs-vsctl get Interface vx-spine1 ofport)
S2=\$(ovs-vsctl get Interface vx-spine2 ofport)
for P in \"\$S1\" \"\$S2\"; do
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,arp,in_port='\"\$P\"',arp_tpa=192.168.201.12,actions=output:'\"\$BK\"
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,ip,in_port='\"\$P\"',nw_dst=192.168.201.12,actions=output:'\"\$BK\"
done
ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,arp,in_port='\"\$BK\"',actions=group:20'
ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,ip,in_port='\"\$BK\"',actions=group:20'
"
remote vm-leaf2 "
set -eu
BR=br-sdn
BK=\$(ovs-vsctl get Interface vx-client-bak ofport)
S1=\$(ovs-vsctl get Interface vx-spine1 ofport)
S2=\$(ovs-vsctl get Interface vx-spine2 ofport)
for P in \"\$S1\" \"\$S2\"; do
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,arp,in_port='\"\$P\"',arp_tpa=192.168.201.11,actions=output:'\"\$BK\"
  ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,ip,in_port='\"\$P\"',nw_dst=192.168.201.11,actions=output:'\"\$BK\"
done
ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,arp,in_port='\"\$BK\"',actions=group:20'
ovs-ofctl -O OpenFlow13 add-flow \"\$BR\" 'cookie=${COOKIE},priority=480,ip,in_port='\"\$BK\"',actions=group:20'
"

remote vm-client 'ip addr replace 192.168.201.11/32 dev vx-client-bak; ip route replace 192.168.201.12/32 dev vx-client-bak src 192.168.201.11'
remote vm-web 'ip addr replace 192.168.201.12/32 dev vx-web-bak; ip route replace 192.168.201.11/32 dev vx-web-bak src 192.168.201.12'

remote vm-client 'ping -n -I 192.168.201.11 -c 4 -W 2 192.168.201.12'
remote vm-web 'ping -n -I 192.168.201.12 -c 4 -W 2 192.168.201.11'
