#!/usr/bin/env bash
# Run from Google Cloud Shell. Stages only vm-client bonding; no HA monitoring or failover yet.
set -Eeuo pipefail
PROJECT='project-d0227366-e7f0-4e39-b78'
ZONE='asia-southeast1-a'
VM='vm-client'
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REMOTE_FILE='/tmp/stage-client-bond-remote.sh'
LOG="$HOME/stage-client-bond-$(date -u +%Y%m%dT%H%M%SZ).log"

cat > "$SELF_DIR/.stage-client-bond-remote-$$.sh" <<'REMOTE'
#!/usr/bin/env bash
set -Eeuo pipefail
PRIMARY='vx-client'
BACKUP='vx-client-bak'
IP='192.168.200.11/24'
SRC='192.168.200.11'
WEB='192.168.200.12'
BOND='bond0'
HTTP="http://192.168.200.12:8080/"
ROLLBACK=0

status() { echo "[$(date -u +%FT%TZ)] $*"; }
verify_http() {
  code=$(curl --fail --silent --show-error --noproxy '*' --interface "$SRC" --connect-timeout 4 --max-time 8 -o /dev/null -w '%{http_code}' "$HTTP")
  [[ "$code" == '200' ]]
}
rollback() {
  local result=$?
  trap - ERR EXIT
  if (( ROLLBACK )); then
    status 'ROLLBACK: restoring original vx-client interface/IP'
    ip addr del "$IP" dev "$BOND" 2>/dev/null || true
    ip link set "$PRIMARY" nomaster 2>/dev/null || true
    ip link set "$BACKUP" nomaster 2>/dev/null || true
    ip link set "$BOND" down 2>/dev/null || true
    ip link delete "$BOND" 2>/dev/null || true
    ip link set "$PRIMARY" up 2>/dev/null || true
    ip link set "$BACKUP" up 2>/dev/null || true
    ip addr replace "$IP" dev "$PRIMARY" || true
    ip route replace 192.168.200.0/24 dev "$PRIMARY" src "$SRC" || true
    status 'ROLLBACK attempted; check HTTP manually'
    verify_http && status 'ROLLBACK_HTTP=200' || status 'ROLLBACK_HTTP_FAILED'
  fi
  return "$result"
}
trap rollback ERR

status 'PRECHECK'
[[ $(hostname -s) == vm-client ]]
ip link show "$PRIMARY" >/dev/null
ip link show "$BACKUP" >/dev/null
[[ ! -e /sys/class/net/$BOND ]] || { echo 'ABORT: bond0 already exists'; exit 2; }
ip -4 addr show dev "$PRIMARY" | grep -Fq "$IP"
[[ $(ip -d link show "$PRIMARY" | grep -c 'vxlan id 2001') -ge 1 ]]
[[ $(ip -d link show "$BACKUP" | grep -c 'vxlan id 2101') -ge 1 ]]
verify_http
status 'PRECHECK_HTTP=200'
status 'BACKUP: baseline state'
ip -br addr show dev "$PRIMARY"
ip -br addr show dev "$BACKUP"
ip route get "$WEB" from "$SRC"

status 'MIGRATE CLIENT TO BOND0 — manual stage, no automatic failover'
# No ARP monitoring yet: this prevents a change of active path before both directions are ready.
modprobe bonding
ip link add "$BOND" type bond mode active-backup miimon 0 arp_interval 0
ROLLBACK=1
ip link set "$BOND" mtu 1400
ip link set "$PRIMARY" down
ip link set "$BACKUP" down
ip addr del "$IP" dev "$PRIMARY"
ip link set "$PRIMARY" master "$BOND"
ip link set "$BACKUP" master "$BOND"
ip link set "$BOND" type bond primary "$PRIMARY"
ip link set "$BOND" up
ip link set "$PRIMARY" up
ip link set "$BACKUP" up
ip addr replace "$IP" dev "$BOND"
ip route replace 192.168.200.0/24 dev "$BOND" src "$SRC"
# Health monitor /32 routes are staging artifacts, not required for this controlled migration.
ip route del 192.168.200.251/32 dev "$PRIMARY" 2>/dev/null || true
ip route del 192.168.200.252/32 dev "$BACKUP" 2>/dev/null || true
sleep 2
status 'BOND STATE'
cat /proc/net/bonding/bond0
status 'ROUTE'
ip route get "$WEB" from "$SRC"
active=$(awk -F': ' '/Currently Active Slave:/{print $2}' /proc/net/bonding/bond0)
[[ "$active" == "$PRIMARY" ]] || { echo "ABORT: unexpected active slave: $active"; false; }
verify_http || { echo 'ABORT: Client-Web HTTP test failed'; false; }
status 'PASS: CLIENT BONDED TO vx-client (LEAF1); HTTP=200; AUTOMATIC LEAF FAILOVER NOT ENABLED'
ROLLBACK=0
trap - ERR
REMOTE
chmod 600 "$SELF_DIR/.stage-client-bond-remote-$$.sh"
trap 'rm -f "$SELF_DIR/.stage-client-bond-remote-$$.sh"' EXIT
{
  echo '== Upload staged remote script =='
  gcloud compute scp "$SELF_DIR/.stage-client-bond-remote-$$.sh" "${VM}:${REMOTE_FILE}" \
    --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet
  echo '== Execute =='
  gcloud compute ssh "$VM" --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command="sudo bash $REMOTE_FILE; result=\$?; rm -f $REMOTE_FILE; exit \$result"
} 2>&1 | tee "$LOG"
echo "Log saved: $LOG"
