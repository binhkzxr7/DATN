#!/usr/bin/env bash
# SDN lab diagnostic collector - read-only on guest VMs
set -uo pipefail

PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
VM_LIST=(vm-controller vm-spine1 vm-spine2 vm-leaf1 vm-leaf2 vm-client vm-web vm-attacker)
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUTDIR="${OUTDIR:-$HOME/sdn-diagnostic-$STAMP}"
mkdir -p "$OUTDIR" || exit 1
chmod 700 "$OUTDIR"

if ! command -v gcloud >/dev/null 2>&1; then
  echo 'ERROR: gcloud CLI not found. Run this in Google Cloud Shell.' >&2
  exit 1
fi
if ! command -v base64 >/dev/null 2>&1; then
  echo 'ERROR: base64 not found.' >&2
  exit 1
fi

# Probe code is transferred via SSH and runs without modifying network/service state.
read -r -d '' REMOTE_PROBE <<'REMOTE' || true
#!/usr/bin/env bash
set -u
export LC_ALL=C
HOST="$(hostname -s)"

section() { printf '\n========== %s ==========\n' "$1"; }
# Never prompt for sudo credentials; continue if privileges are missing.
run() {
  printf '\n$'
  printf ' %q' "$@"
  printf '\n'
  timeout 12s "$@" 2>&1 || printf '[command failed or timed out; exit=%s]\n' "$?"
}
rootrun() {
  printf '\n$ sudo -n'
  printf ' %q' "$@"
  printf '\n'
  timeout 12s sudo -n "$@" 2>&1 || printf '[sudo unavailable / command failed / timed out; exit=%s]\n' "$?"
}

section 'IDENTITY / CLOCK'
run hostname -f
run date -u '+%Y-%m-%dT%H:%M:%SZ'
run uptime

section 'NETWORK / ADDRESSES / ROUTES'
run ip -br -4 addr
run ip -4 route
run ip -4 neigh show

case "$HOST" in
  vm-controller)
    section 'CONTROLLER / PROCESS / PORTS'
    run bash -c "ps -eo pid,etimes,pcpu,pmem,args | grep -E '[o]rg.apache.karaf.main.Main|[o]pendaylight/bin/karaf' | cut -c 1-220"
    rootrun ss -ltnp
    section 'RESTCONF LOCAL STATUS WITHOUT AUTH'
    run curl -sS --connect-timeout 3 --max-time 8 -o /dev/null -w 'RESTCONF_HTTP=%{http_code}\n' http://127.0.0.1:8181/rests/data/opendaylight-inventory:nodes
    section 'CONTROLLER LOG TAIL'
    rootrun tail -n 45 /opt/aiguard/opendaylight/data/log/karaf.log
    ;;
  vm-leaf1|vm-leaf2|vm-spine1|vm-spine2)
    section 'OVS BRIDGE / CONTROLLER'
    rootrun ovs-vsctl show
    rootrun ovs-vsctl get Controller br-sdn is_connected
    rootrun ovs-vsctl get Bridge br-sdn fail_mode
    section 'OF PORT MAPPING'
    rootrun ovs-ofctl -O OpenFlow13 show br-sdn
    section 'FLOWS'
    rootrun ovs-ofctl -O OpenFlow13 dump-flows br-sdn
    section 'GROUPS'
    rootrun ovs-ofctl -O OpenFlow13 dump-groups br-sdn
    section 'GROUP STATS'
    rootrun ovs-ofctl -O OpenFlow13 dump-group-stats br-sdn
    section 'BFD (RELEVANT TUNNELS)'
    for t in vx-spine1 vx-spine2 vx-leaf1 vx-leaf2; do
      if sudo -n ovs-vsctl --if-exists get Interface "$t" name 2>/dev/null | grep -q "^\"\?$t\"\?$"; then
        rootrun ovs-vsctl --columns=name,bfd,bfd_status list Interface "$t"
      fi
    done
    section 'SYSTEMD RESTORE STATE'
    case "$HOST" in
      vm-spine1) SERVICE=sdn-spine1-flows.service ;;
      *) SERVICE=restore-sdn-flows.service ;;
    esac
    rootrun systemctl status "$SERVICE" --no-pager -l
    rootrun systemctl cat "$SERVICE"
    rootrun journalctl -b -u "$SERVICE" -n 30 --no-pager
    section 'OVS RECENT LOG (FILTERED)'
    rootrun bash -c "grep -Ei 'fail_open|connmgr|disconnect|reconnect|error|warn' /var/log/openvswitch/ovs-vswitchd.log | tail -n 35"
    ;;
  vm-client)
    section 'VXLAN CLIENT'
    run ip -d link show vx-client
    run ip -br addr show vx-client
    run ip -4 route get 192.168.200.12
    run ip neigh show dev vx-client
    rootrun systemctl status restore-host-vxlan.service --no-pager -l
    section 'LOW-RATE NETWORK PROBE'
    run ping -n -I 192.168.200.11 -c 3 -W 2 192.168.200.12
    run curl -sS --noproxy '*' --interface 192.168.200.11 --connect-timeout 3 --max-time 8 -o /dev/null -w 'WEB_HTTP=%{http_code}\n' http://192.168.200.12:8080/
    section 'NEIGHBOR AFTER PROBE'
    run ip neigh show dev vx-client
    ;;
  vm-web)
    section 'VXLAN WEB / HTTP'
    run ip -d link show vx-web
    run ip -br addr show vx-web
    run ip neigh show dev vx-web
    rootrun systemctl status restore-host-vxlan.service --no-pager -l
    rootrun systemctl status sdn-web.service --no-pager -l
    rootrun ss -ltnp
    run curl -sS --noproxy '*' --connect-timeout 3 --max-time 6 -o /dev/null -w 'LOCAL_WEB_HTTP=%{http_code}\n' http://192.168.200.12:8080/
    ;;
  vm-attacker)
    section 'ATTACKER CONNECTIVITY (NO ATTACK TRAFFIC GENERATED)'
    run ip -d link show vx-attacker
    run ip -4 route get 10.10.0.21
    ;;
esac
section 'PROBE FINISHED'
REMOTE

# base64 to keep the gcloud --command argument quoting predictable.
PAYLOAD="$(printf '%s\n' "$REMOTE_PROBE" | base64 | tr -d '\n')"
COMMAND="printf '%s' '$PAYLOAD' | base64 -d | bash"

printf 'Project: %s\nZone: %s\nOutput: %s\n' "$PROJECT" "$ZONE" "$OUTDIR" | tee "$OUTDIR/README.txt"
printf 'VM\tSTATUS\tLOG\n' > "$OUTDIR/summary.tsv"

for VM in "${VM_LIST[@]}"; do
  echo "===== Checking $VM ====="
  LOG="$OUTDIR/$VM.txt"
  # IAP is forced even on VMs that have an external IP.
  if timeout 115s gcloud compute ssh "$VM" \
      --project="$PROJECT" --zone="$ZONE" \
      --tunnel-through-iap --quiet \
      --command="$COMMAND" \
      -- -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=10 -o ServerAliveCountMax=2 \
      >"$LOG" 2>&1; then
    STATE="OK"
  else
    RC="$?"
    STATE="SSH_ERROR_$RC"
    echo "[COLLECTOR] SSH failed / timed out. See $LOG" >> "$LOG"
  fi
  printf '%s\t%s\t%s\n' "$VM" "$STATE" "$VM.txt" >> "$OUTDIR/summary.tsv"
  echo "$VM => $STATE"
done

cp "$OUTDIR/summary.tsv" "$OUTDIR/README_summary.tsv"
ARCHIVE="${OUTDIR}.tar.gz"
tar -C "$(dirname "$OUTDIR")" -czf "$ARCHIVE" "$(basename "$OUTDIR")"
chmod 600 "$ARCHIVE"
echo
printf 'DONE\nSummary: %s\nReport archive: %s\n' "$OUTDIR/summary.tsv" "$ARCHIVE"
echo 'Review logs and redact secrets/private identifiers before sharing.'
