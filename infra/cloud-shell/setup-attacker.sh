#!/usr/bin/env bash
# SDN lab: Attacker VXLAN VNI 2003 on Leaf1. Intended for Google Cloud Shell.
set -Eeuo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
SSH=(--project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet)

remote() {
  local vm="$1" payload="$2" b64
  b64=$(printf '%s' "$payload" | base64 -w0)
  echo "===== $vm ====="
  gcloud compute ssh "$vm" "${SSH[@]}" --command="printf '%s' '$b64' | base64 -d | sudo bash -s"
}

check_client() {
  gcloud compute ssh vm-client "${SSH[@]}" --command="bash -c 'ping -I 192.168.200.11 -c 2 -W 2 192.168.200.12 && curl -fsS --noproxy \"*\" --interface 192.168.200.11 --connect-timeout 4 -o /dev/null http://192.168.200.12:8080/'"
}

echo '[1/4] Existing Client-Web baseline'
if ! check_client; then
  echo 'ERROR: Client-Web baseline FAILED. Run ~/restore-sdn-lab.sh first.' >&2
  exit 1
fi

echo '[2/4] Configure vm-attacker host and persistence'
read -r -d '' HOST_SCRIPT <<'REMOTE' || true
set -Eeuo pipefail
[[ $(hostname -s) == vm-attacker ]]
[[ $(ip -4 -o addr show ens4) == *'10.10.0.33/'* ]]
if ip link show vx-attacker &>/dev/null; then
  ip -d link show vx-attacker | grep -q 'vxlan id 2003 remote 10.10.0.21 local 10.10.0.33' || { echo 'ERROR: vx-attacker exists with unexpected settings'; exit 1; }
fi
cat >/usr/local/sbin/restore-attacker-vxlan.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
for i in $(seq 1 60); do
  ip -4 -o addr show ens4 | grep -q '10.10.0.33/' && break
  sleep 1
done
ip -4 -o addr show ens4 | grep -q '10.10.0.33/'
if ! ip link show vx-attacker &>/dev/null; then
 ip link add vx-attacker type vxlan id 2003 dev ens4 local 10.10.0.33 remote 10.10.0.21 dstport 4789
fi
ip -d link show vx-attacker | grep -q 'vxlan id 2003 remote 10.10.0.21 local 10.10.0.33'
ip link set vx-attacker mtu 1400
ip addr replace 192.168.200.13/24 dev vx-attacker
ip link set vx-attacker up
EOF
chmod 755 /usr/local/sbin/restore-attacker-vxlan.sh
cat >/etc/systemd/system/restore-attacker-vxlan.service <<'EOF'
[Unit]
Description=Restore SDN Attacker VXLAN interface
Wants=network-online.target
After=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/restore-attacker-vxlan.sh
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now restore-attacker-vxlan.service
systemctl restart restore-attacker-vxlan.service
ip -br -4 addr show vx-attacker
REMOTE
remote vm-attacker "$HOST_SCRIPT"

echo '[3/4] Configure Leaf1 port, forwarding and persistence'
read -r -d '' LEAF_SCRIPT <<'REMOTE' || true
set -Eeuo pipefail
[[ $(hostname -s) == vm-leaf1 ]]
ovs-vsctl br-exists br-sdn
[[ $(ovs-vsctl get Controller br-sdn is_connected) == true ]]
[[ $(ovs-vsctl get Interface vx-client ofport) =~ ^[1-9][0-9]*$ ]]
[[ $(ovs-vsctl get Interface vx-spine1 ofport) =~ ^[1-9][0-9]*$ ]]
[[ $(ovs-vsctl get Interface vx-spine2 ofport) =~ ^[1-9][0-9]*$ ]]
# Refuse to overwrite mismatched existing interface.
if ovs-vsctl --if-exists get Interface vx-attacker name | grep -q 'vx-attacker'; then
  OPT=$(ovs-vsctl get Interface vx-attacker options)
  [[ "$OPT" == *'key="2003"'* && "$OPT" == *'remote_ip="10.10.0.33"'* && "$OPT" == *'local_ip="10.10.0.21"'* ]] || { echo "ERROR: Unexpected vx-attacker options: $OPT"; exit 1; }
else
  ovs-vsctl --may-exist add-port br-sdn vx-attacker -- set Interface vx-attacker type=vxlan options:local_ip=10.10.0.21 options:remote_ip=10.10.0.33 options:key=2003 options:dst_port=4789
fi
cat > /usr/local/sbin/restore-attacker-access.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
BR=br-sdn
get_port() { local p; p=$(ovs-vsctl get Interface "$1" ofport); [[ "$p" =~ ^[1-9][0-9]*$ ]] || return 1; printf '%s' "$p"; }
AT=$(get_port vx-attacker)
CL=$(get_port vx-client)
S1=$(get_port vx-spine1)
S2=$(get_port vx-spine2)
ovs-ofctl -O OpenFlow13 dump-groups "$BR" | grep -q 'group_id=20,' || { echo 'Missing Group 20'; exit 1; }
# Attacker->remote via Spine. Attacker <-> Client local switching rules have higher priority.
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=450,in_port=$AT,actions=group:20"
# Return traffic for 192.168.200.13 from both spine ports.
for SP in "$S1" "$S2"; do
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=460,in_port=$SP,arp,arp_tpa=192.168.200.13,actions=output:$AT"
  ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=460,in_port=$SP,ip,nw_dst=192.168.200.13,actions=output:$AT"
done
# Local Client<->Attacker: target-specific ARP and IPv4 (no change to Client-Web forwarding).
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=460,in_port=$CL,arp,arp_tpa=192.168.200.13,actions=output:$AT"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=460,in_port=$CL,ip,nw_dst=192.168.200.13,actions=output:$AT"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=460,in_port=$AT,arp,arp_tpa=192.168.200.11,actions=output:$CL"
ovs-ofctl -O OpenFlow13 add-flow "$BR" "cookie=0x5003,priority=460,in_port=$AT,ip,nw_dst=192.168.200.11,actions=output:$CL"
# The VM still owns baseline flows; no global delete.
EOF
chmod 755 /usr/local/sbin/restore-attacker-access.sh
# Persist extra rules within existing flow restore script (idempotent, one invocation).
SRC=/usr/local/sbin/restore-sdn-flows.sh
[[ -f "$SRC" ]] || { echo 'ERROR: missing restore-sdn-flows.sh'; exit 1; }
if ! grep -q 'SDN_ATTACKER_ACCESS_V1' "$SRC"; then
  cp -a "$SRC" "${SRC}.bak.attacker.$(date -u +%Y%m%dT%H%M%SZ)"
  cat >> "$SRC" <<'EOF'

# SDN_ATTACKER_ACCESS_V1
if [[ "$(hostname -s)" == "vm-leaf1" ]]; then
  /usr/local/sbin/restore-attacker-access.sh
fi
EOF
fi
/usr/local/sbin/restore-attacker-access.sh
printf 'Attacker ofport: '; ovs-vsctl get Interface vx-attacker ofport
printf 'Attacker flows: '; ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep -c 'cookie=0x5003'
REMOTE
remote vm-leaf1 "$LEAF_SCRIPT"

echo '[4/4] Verify Attacker -> Web / Client; ensure Client-Web unchanged'
TEST='set -e; ip -br -4 addr show vx-attacker; ping -I 192.168.200.13 -c 3 -W 2 192.168.200.12; ping -I 192.168.200.13 -c 3 -W 2 192.168.200.11; curl --fail --silent --show-error --noproxy "*" --interface 192.168.200.13 --connect-timeout 5 -o /dev/null -w "ATTACKER_WEB_HTTP=%{http_code}\n" http://192.168.200.12:8080/'
TEST_B64=$(printf '%s' "$TEST" | base64 -w0)
if ! gcloud compute ssh vm-attacker "${SSH[@]}" --command="printf '%s' '$TEST_B64' | base64 -d | bash"; then
 echo 'FAIL: Attacker connectivity; collect OVS dump-flows and neighbor states.' >&2
 exit 1
fi
check_client || { echo 'FAIL: Client-Web regression'; exit 1; }
echo 'PASS: ATTACKER OVERLAY READY; CLIENT-WEB BASELINE OK'
