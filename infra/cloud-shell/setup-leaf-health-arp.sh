#!/usr/bin/env bash
# Stage 2: dedicated, local-only ARP health targets for VXLAN leaf failover.
# No bonding, no move of host IP, no VM restart.
set -Eeuo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="$HOME/leaf-health-arp-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1
ssh_vm() {
 local vm="$1" payload="$2" encoded
 encoded="$(printf '%s' "$payload" | base64 | tr -d '\n')"
 echo "===== $vm ====="
 gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet \
 --command="printf '%s' '$encoded' | base64 -d | sudo bash"
}
baseline() {
 ssh_vm vm-client 'set -e; code=$(curl --noproxy "*" --interface 192.168.200.11 --connect-timeout 5 --max-time 12 -sS -o /dev/null -w "%{http_code}" http://192.168.200.12:8080/); echo "EXISTING_HTTP=$code"; test "$code" = 200'
}
leaf1=$(cat <<'REMOTE'
set -Eeuo pipefail
BR=br-sdn; MON=192.168.200.251; OTHER=192.168.200.252
[[ "$(ovs-vsctl get Controller "$BR" is_connected)" == true ]]
for ifname in vx-client vx-web-bak; do
  port=$(ovs-vsctl get Interface "$ifname" ofport)
  [[ "$port" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid port $ifname=$port"; exit 10; }
done
if ip -4 addr show dev "$BR" | grep -qF "$MON/"; then
  echo 'Monitor IP already on br-sdn'
else
  if ip -4 addr | grep -qF "$MON/"; then echo 'IP conflicts with another local interface'; exit 11; fi
  ip address add "$MON/32" dev "$BR"
fi
for ifname in vx-client vx-web-bak; do
  port=$(ovs-vsctl get Interface "$ifname" ofport)
  case "$ifname" in vx-client) HOST_IP=192.168.200.11;; vx-web-bak) HOST_IP=192.168.200.12;; esac
  # Host -> its OWN leaf's ARP target: LOCAL. Never forward probes to the other Leaf.
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6c01,priority=650,arp,arp_op=1,in_port=$port,arp_tpa=$MON,actions=LOCAL"
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6c01,priority=650,arp,arp_op=1,in_port=$port,arp_tpa=$OTHER,actions=drop"
  # Kernel's ARP reply to host through the correct VXLAN port.
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6c01,priority=650,arp,arp_op=2,in_port=LOCAL,arp_spa=$MON,arp_tpa=$HOST_IP,actions=output:$port"
done
count=$(ovs-ofctl -O OpenFlow13 dump-flows "$BR" | grep -c 'cookie=0x6c01,')
[[ "$count" -ge 6 ]] || { echo "Missing monitor rules: $count"; exit 12; }
ip -4 -o addr show dev "$BR" | grep -F "$MON/32"
echo "PASS: Leaf1 ARP target $MON with $count rules"
REMOTE
)
leaf2=$(cat <<'REMOTE'
set -Eeuo pipefail
BR=br-sdn; MON=192.168.200.252; OTHER=192.168.200.251
[[ "$(ovs-vsctl get Controller "$BR" is_connected)" == true ]]
for ifname in vx-web vx-client-bak; do
  port=$(ovs-vsctl get Interface "$ifname" ofport)
  [[ "$port" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid port $ifname=$port"; exit 10; }
done
if ip -4 addr show dev "$BR" | grep -qF "$MON/"; then
  echo 'Monitor IP already on br-sdn'
else
  if ip -4 addr | grep -qF "$MON/"; then echo 'IP conflicts with another local interface'; exit 11; fi
  ip address add "$MON/32" dev "$BR"
fi
for ifname in vx-web vx-client-bak; do
  port=$(ovs-vsctl get Interface "$ifname" ofport)
  case "$ifname" in vx-web) HOST_IP=192.168.200.12;; vx-client-bak) HOST_IP=192.168.200.11;; esac
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6c01,priority=650,arp,arp_op=1,in_port=$port,arp_tpa=$MON,actions=LOCAL"
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6c01,priority=650,arp,arp_op=1,in_port=$port,arp_tpa=$OTHER,actions=drop"
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6c01,priority=650,arp,arp_op=2,in_port=LOCAL,arp_spa=$MON,arp_tpa=$HOST_IP,actions=output:$port"
done
count=$(ovs-ofctl -O OpenFlow13 dump-flows "$BR" | grep -c 'cookie=0x6c01,')
[[ "$count" -ge 6 ]] || { echo "Missing monitor rules: $count"; exit 12; }
ip -4 -o addr show dev "$BR" | grep -F "$MON/32"
echo "PASS: Leaf2 ARP target $MON with $count rules"
REMOTE
)
echo '[1/4] Baseline HTTP'; baseline
echo '[2/4] Leaf1 health endpoint'; ssh_vm vm-leaf1 "$leaf1"
echo '[3/4] Leaf2 health endpoint'; ssh_vm vm-leaf2 "$leaf2"
echo '[4/4] Baseline HTTP'; baseline
echo 'PASS: LEAF HEALTH ARP STAGING (ARP responses NOT yet tested)'
echo "Log: $LOG"
