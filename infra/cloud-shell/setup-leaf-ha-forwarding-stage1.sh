#!/usr/bin/env bash
# Stage 1: non-disruptive forwarding rules for backup ingress VXLAN ports.
# Does NOT create a bond or redirect existing active-host ingress traffic.
set -Eeuo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="$HOME/leaf-ha-forwarding-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1

ssh_vm() {
  local vm="$1" data="$2" encoded
  encoded="$(printf '%s' "$data" | base64 | tr -d '\n')"
  echo "===== $vm ====="
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet \
    --command="printf '%s' '$encoded' | base64 -d | sudo bash"
}

baseline() {
  ssh_vm vm-client 'set -e; code=$(curl --noproxy "*" --interface 192.168.200.11 --connect-timeout 5 --max-time 12 -sS -o /dev/null -w "%{http_code}" http://192.168.200.12:8080/); echo "EXISTING_HTTP=$code"; test "$code" = 200'
}

leaf1=$(cat <<'REMOTE'
set -Eeuo pipefail
BR=br-sdn
for name in vx-web-bak vx-client vx-attacker vx-spine1 vx-spine2; do
  port=$(ovs-vsctl get Interface "$name" ofport)
  [[ "$port" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid $name ofport=$port"; exit 20; }
done
[[ "$(ovs-vsctl get Controller "$BR" is_connected)" == true ]] || { echo 'ODL disconnected'; exit 21; }
BK=$(ovs-vsctl get Interface vx-web-bak ofport)
CL=$(ovs-vsctl get Interface vx-client ofport)
AT=$(ovs-vsctl get Interface vx-attacker ofport)
# Only match traffic ENTERING from backup Web (which is standby today).
# Send local Web->Client/Attacker directly; other IPv4/ARP -> spine.
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=480,arp,in_port=$BK,arp_tpa=192.168.200.11,actions=output:$CL"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=480,ip,in_port=$BK,nw_dst=192.168.200.11,actions=output:$CL"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=480,arp,in_port=$BK,arp_tpa=192.168.200.13,actions=output:$AT"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=480,ip,in_port=$BK,nw_dst=192.168.200.13,actions=output:$AT"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=440,arp,in_port=$BK,actions=group:20"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=440,ip,in_port=$BK,actions=group:20"
count=$(ovs-ofctl -O OpenFlow13 dump-flows "$BR" | grep -c 'cookie=0x6b01,')
[[ "$count" -ge 6 ]] || { echo "Missing flows: $count/6"; exit 22; }
echo "PASS: leaf1 backup web ingress rules ($count)"
REMOTE
)
leaf2=$(cat <<'REMOTE'
set -Eeuo pipefail
BR=br-sdn
for name in vx-client-bak vx-web vx-spine1 vx-spine2; do
  port=$(ovs-vsctl get Interface "$name" ofport)
  [[ "$port" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid $name ofport=$port"; exit 20; }
done
[[ "$(ovs-vsctl get Controller "$BR" is_connected)" == true ]] || { echo 'ODL disconnected'; exit 21; }
BK=$(ovs-vsctl get Interface vx-client-bak ofport)
WEB=$(ovs-vsctl get Interface vx-web ofport)
# Only match traffic ENTERING from backup Client (standby today).
# Client->Web is local if Client is later activated on Leaf2.
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=480,arp,in_port=$BK,arp_tpa=192.168.200.12,actions=output:$WEB"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=480,ip,in_port=$BK,nw_dst=192.168.200.12,actions=output:$WEB"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=440,arp,in_port=$BK,actions=group:20"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x6b01,priority=440,ip,in_port=$BK,actions=group:20"
count=$(ovs-ofctl -O OpenFlow13 dump-flows "$BR" | grep -c 'cookie=0x6b01,')
[[ "$count" -ge 4 ]] || { echo "Missing flows: $count/4"; exit 22; }
echo "PASS: leaf2 backup client ingress rules ($count)"
REMOTE
)

printf 'Leaf HA forwarding stage1 | log=%s\n' "$LOG"
echo '[1/4] Validate existing HTTP'
baseline
echo '[2/4] Configure backup ingress on Leaf1'
ssh_vm vm-leaf1 "$leaf1"
echo '[3/4] Configure backup ingress on Leaf2'
ssh_vm vm-leaf2 "$leaf2"
echo '[4/4] Verify existing HTTP still 200'
baseline
echo 'PASS: LEAF HA FORWARDING STAGE 1; NO ACTIVE-PATH REDIRECTION'
echo "Log: $LOG"
