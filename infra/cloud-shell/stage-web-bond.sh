#!/usr/bin/env bash
# Run in GCP Cloud Shell. Stage vm-web bond0, without enabling automatic failover.
set -Eeuo pipefail
PROJECT='project-d0227366-e7f0-4e39-b78'
ZONE='asia-southeast1-a'
TMP_DIR=$(mktemp -d)
LOG="$HOME/stage-web-bond-$(date -u +%Y%m%dT%H%M%SZ).log"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/web-stage.sh" <<'REMOTE'
#!/usr/bin/env bash
set -Eeuo pipefail
P=vx-web
B=vx-web-bak
IP=192.168.200.12/24
SRC=192.168.200.12
CLIENT=192.168.200.11
ROLLBACK=0
log(){ echo "[$(date -u +%FT%TZ)] $*"; }
restore(){
  log 'ROLLBACK: restore original Web VXLAN attachment'
  ip addr del "$IP" dev bond0 2>/dev/null || true
  ip link set "$P" nomaster 2>/dev/null || true
  ip link set "$B" nomaster 2>/dev/null || true
  ip link set bond0 down 2>/dev/null || true
  ip link delete bond0 2>/dev/null || true
  ip link set "$P" up 2>/dev/null || true
  ip link set "$B" up 2>/dev/null || true
  ip addr replace "$IP" dev "$P"
  ip route replace 192.168.200.0/24 dev "$P" src "$SRC"
  log 'ROLLBACK completed (verify external HTTP from Client)'
}
on_error(){
  local rc=$?
  trap - ERR
  if (( ROLLBACK )); then restore || true; fi
  exit "$rc"
}
trap on_error ERR
log 'PRECHECK'
[[ $(hostname -s) == vm-web ]]
[[ ! -e /sys/class/net/bond0 ]] || { echo 'ABORT: bond0 already exists'; exit 2; }
ip link show "$P" >/dev/null
ip link show "$B" >/dev/null
ip -4 addr show dev "$P" | grep -Fq "$IP"
ip -d link show "$P" | grep -q 'vxlan id 2002'
ip -d link show "$B" | grep -q 'vxlan id 2102'
systemctl is-active --quiet sdn-web.service
log 'STAGE bond0 active-backup (no automatic link monitoring)'
modprobe bonding
ip link add bond0 type bond mode active-backup miimon 0 arp_interval 0
ROLLBACK=1
ip link set bond0 mtu 1400
ip link set "$P" down
ip link set "$B" down
ip addr del "$IP" dev "$P"
ip link set "$P" master bond0
ip link set "$B" master bond0
ip link set bond0 type bond primary "$P"
ip link set bond0 up
ip link set "$P" up
ip link set "$B" up
ip addr replace "$IP" dev bond0
ip route replace 192.168.200.0/24 dev bond0 src "$SRC"
ip route del 192.168.200.252/32 dev "$P" 2>/dev/null || true
ip route del 192.168.200.251/32 dev "$B" 2>/dev/null || true
sleep 2
log 'BOND STATE'
cat /proc/net/bonding/bond0
[[ $(awk -F': ' '/Currently Active Slave:/{print $2}' /proc/net/bonding/bond0) == "$P" ]]
ip -4 addr show dev bond0 | grep -Fq "$IP"
systemctl is-active --quiet sdn-web.service
ss -ltn | grep -q '192.168.200.12:8080'
log 'PASS: WEB BONDED; service listening. Awaiting external HTTP test from Client.'
# Do not disarm rollback mechanism until local checks completed.
ROLLBACK=0
trap - ERR
REMOTE

cat > "$TMP_DIR/web-rollback.sh" <<'REMOTE'
#!/usr/bin/env bash
set -Eeuo pipefail
IP=192.168.200.12/24
SRC=192.168.200.12
ip addr del "$IP" dev bond0 2>/dev/null || true
ip link set vx-web nomaster 2>/dev/null || true
ip link set vx-web-bak nomaster 2>/dev/null || true
ip link set bond0 down 2>/dev/null || true
ip link delete bond0 2>/dev/null || true
ip link set vx-web up
ip link set vx-web-bak up
ip addr replace "$IP" dev vx-web
ip route replace 192.168.200.0/24 dev vx-web src "$SRC"
echo 'Web rollback to vx-web complete'
REMOTE

ssh_vm(){
  local vm=$1; shift
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet --command="$*"
}
check_http(){
  ssh_vm vm-client "curl --fail --silent --show-error --noproxy '*' --interface 192.168.200.11 --connect-timeout 5 --max-time 10 -o /dev/null -w 'CLIENT_WEB_HTTP=%{http_code}\n' http://192.168.200.12:8080/"
}
rollback_web(){
  echo 'WARNING: Verification failed; rolling Web back to vx-web'
  ssh_vm vm-web 'sudo bash /tmp/stage-web-bond-rollback.sh' || echo 'ERROR: Manual rollback required on vm-web'
  check_http || echo 'ERROR: HTTP still unavailable after rollback'
}

{
  echo '=== PRECHECK Client -> Web ==='
  check_http
  echo '=== UPLOAD stage + rollback to vm-web ==='
  gcloud compute scp "$TMP_DIR/web-stage.sh" vm-web:/tmp/stage-web-bond-remote.sh \
    --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet
  gcloud compute scp "$TMP_DIR/web-rollback.sh" vm-web:/tmp/stage-web-bond-rollback.sh \
    --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet
  echo '=== MIGRATE Web ==='
  if ! ssh_vm vm-web 'sudo bash /tmp/stage-web-bond-remote.sh'; then
    rollback_web
    exit 1
  fi
  echo '=== VERIFY Client -> Web after migration ==='
  result=1
  for i in 1 2 3 4 5; do
    if check_http; then result=0; break; fi
    sleep 2
  done
  if (( result != 0 )); then
    rollback_web
    exit 1
  fi
  echo 'PASS: WEB BONDED TO vx-web (LEAF2); CLIENT-WEB HTTP 200; AUTO FAILOVER NOT ENABLED'
  echo 'NOTE: This runtime bond0 configuration is not persistent across vm-web reboot.'
} 2>&1 | tee "$LOG"
echo "Log saved: $LOG"
