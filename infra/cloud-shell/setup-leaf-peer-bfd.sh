#!/usr/bin/env bash
# Leaf HA stage: enable BFD on the EXISTING direct Leaf1<->Leaf2 VXLAN (VNI 1001).
# Does not change Flow rules, bonds, host IPs, or routes.
set -Eeuo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="$HOME/leaf-peer-bfd-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1

ssh_vm() {
  local vm="$1" script="$2" encoded
  encoded="$(printf '%s' "$script" | base64 | tr -d '\n')"
  echo "===== $vm ====="
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet \
    --command="printf '%s' '$encoded' | base64 -d | sudo bash"
}

check_http() {
  ssh_vm vm-client 'set -Eeuo pipefail
code=$(curl --noproxy "*" --interface 192.168.200.11 --connect-timeout 5 --max-time 12 -sS -o /dev/null -w "%{http_code}" http://192.168.200.12:8080/)
echo "CLIENT_WEB_HTTP=$code"
test "$code" = 200'
}

configure_side() {
  local vm="$1" iface="$2" local_ip="$3" remote_ip="$4"
  ssh_vm "$vm" "set -Eeuo pipefail
p=\$(ovs-vsctl get Interface '$iface' ofport)
[[ \"\$p\" =~ ^[1-9][0-9]*\$ ]] || { echo 'INVALID_OFPORT'; exit 2; }
actual_local=\$(ovs-vsctl get Interface '$iface' options:local_ip | tr -d '\"')
actual_remote=\$(ovs-vsctl get Interface '$iface' options:remote_ip | tr -d '\"')
actual_vni=\$(ovs-vsctl get Interface '$iface' options:key | tr -d '\"')
[[ \"\$actual_local\" == '$local_ip' && \"\$actual_remote\" == '$remote_ip' && \"\$actual_vni\" == 1001 ]] || { echo 'DIRECT_VXLAN_MISMATCH'; exit 3; }
[[ \"\$(ovs-vsctl get Controller br-sdn is_connected)\" == true ]] || { echo 'ODL_NOT_CONNECTED'; exit 4; }
ovs-vsctl set Interface '$iface' bfd:enable=true bfd:min_tx=300 bfd:min_rx=300 bfd:mult=3
echo 'BFD_CONFIGURED'"
}

check_side() {
  local vm="$1" iface="$2"
  ssh_vm "$vm" "set -Eeuo pipefail
for i in \$(seq 1 15); do
  state=\$(ovs-vsctl get Interface '$iface' bfd_status:state 2>/dev/null | tr -d '\"' || true)
  forwarding=\$(ovs-vsctl get Interface '$iface' bfd_status:forwarding 2>/dev/null | tr -d '\"' || true)
  echo \"BFD '$iface' state=\$state forwarding=\$forwarding (attempt \$i/15)\"
  if [[ \"\$state\" == up && \"\$forwarding\" == true ]]; then
    echo 'PASS: PEER BFD HEALTHY'
    exit 0
  fi
  sleep 2
done
echo 'FAIL: Peer BFD did not reach UP+forwarding'
ovs-vsctl --columns=name,bfd,bfd_status list Interface '$iface'
exit 1"
}

echo '[1/6] Verify baseline HTTP'; check_http
echo '[2/6] Configure Leaf1 direct BFD'; configure_side vm-leaf1 vx-leaf2 10.10.0.21 10.10.0.22
echo '[3/6] Configure Leaf2 direct BFD'; configure_side vm-leaf2 vx-leaf1 10.10.0.22 10.10.0.21
echo '[4/6] Check Leaf1 BFD'; check_side vm-leaf1 vx-leaf2
echo '[5/6] Check Leaf2 BFD'; check_side vm-leaf2 vx-leaf1
echo '[6/6] Verify baseline HTTP again'; check_http
echo 'PASS: DIRECT LEAF-PEER BFD READY; BASELINE HTTP OK'
echo 'NOTE: No host bonding or leaf failover configured yet.'
echo "Log: $LOG"
