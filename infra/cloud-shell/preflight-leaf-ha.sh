#!/usr/bin/env bash
# Read-only GCP SDN leaf HA preflight. Run in Google Cloud Shell.
set -u
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
DIR="$HOME/leaf-ha-preflight-$STAMP"
mkdir -p "$DIR"
REMOTE=$(cat <<'EOS'
set +e
echo "===== HOST / BOOT ====="
hostname -s; date -u +%FT%TZ; uptime -p
printf '\n===== INTERFACES =====\n'
ip -br -4 addr
ip -d -o link show | grep -E 'vxlan|bond|master|ens4' | cut -c 1-260
printf '\n===== ROUTES / NEIGHBORS =====\n'
ip -4 route
ip -4 neigh
printf '\n===== VXLAN DETAILS =====\n'
for iface in vx-client vx-web vx-attacker vx-client-backup vx-web-backup; do
  if ip link show "$iface" >/dev/null 2>&1; then ip -d link show "$iface"; fi
done
printf '\n===== BOND CAPABILITY / STATE =====\n'
if test -e /proc/net/bonding/bond0; then cat /proc/net/bonding/bond0; fi
modinfo bonding 2>/dev/null | head -n 5
printf '\n===== LOCAL SERVICES =====\n'
for s in restore-host-vxlan.service restore-attacker-vxlan.service sdn-web.service; do
  systemctl show "$s" -p LoadState -p ActiveState -p Result --no-pager 2>/dev/null | sed "1i --- $s";
done
printf '\n===== HOST VXLAN RESTORE SCRIPT =====\n'
if [ -f /usr/local/sbin/restore-host-vxlan.sh ]; then sed -n '1,180p' /usr/local/sbin/restore-host-vxlan.sh; fi
printf '\n===== OVS STATUS =====\n'
if command -v ovs-vsctl >/dev/null 2>&1; then
  ovs-vsctl show
  ovs-vsctl --format=table --columns=name,ofport,type,options list Interface
  ovs-vsctl get Controller br-sdn is_connected
  ovs-ofctl -O OpenFlow13 dump-flows br-sdn
  ovs-ofctl -O OpenFlow13 dump-groups br-sdn
  ovs-vsctl --columns=name,bfd,bfd_status list Interface vx-spine1 vx-spine2 2>/dev/null
fi
printf '\n===== RESTORE ENTRYPOINTS (ONLY RELEVANT LINES) =====\n'
for f in /usr/local/sbin/restore-sdn-flows.sh /usr/local/sbin/restore-attacker-access.sh; do
  if [ -f "$f" ]; then echo "--- $f"; grep -nE 'HOST|cookie=|priority=|group:|add-flow|mod-flow|add-group|vx-|ovs-ofctl|ACCESS_|^if |^for ' "$f" | head -n 120; fi
done
EOS
)
PAYLOAD=$(printf '%s' "$REMOTE" | base64 -w0)
FAILED=0
for VM in vm-client vm-web vm-attacker vm-leaf1 vm-leaf2 vm-spine1 vm-spine2; do
  echo "===== $VM ====="
  if gcloud compute ssh "$VM" --project="$PROJECT" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command="printf %s '$PAYLOAD' | base64 -d | sudo bash" >"$DIR/$VM.txt" 2>&1; then
    echo "PASS: collected $VM"
  else
    echo "WARN: unable to collect $VM (see report)"
    FAILED=$((FAILED+1))
  fi
done
cat > "$DIR/README.txt" <<EOS
Read-only Leaf HA preflight | Project: $PROJECT | Zone: $ZONE
Collected: $STAMP | SSH failures: $FAILED
Review output for sensitive environment information before sharing.
EOS
ARCHIVE="$DIR.tar.gz"
tar -czf "$ARCHIVE" -C "$HOME" "$(basename "$DIR")"
echo "Report: $ARCHIVE"
echo "SSH failures: $FAILED"
