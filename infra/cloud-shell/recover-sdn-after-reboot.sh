#!/usr/bin/env bash
# Recover existing SDN baseline + staged Leaf HA after a VM restart.
# Run in Google Cloud Shell. It never creates bond0 or changes ens4.
set -Eeuo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="$HOME/recover-sdn-after-reboot-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1

required=(restore-sdn-lab.sh prepare-leaf-ha.sh setup-leaf-ha-forwarding-stage1.sh setup-leaf-health-arp.sh verify-leaf-arp.sh)
for script in "${required[@]}"; do
  if [[ ! -f "$HOME/$script" ]]; then
    echo "MISSING: $HOME/$script"
    echo 'Upload the original script to Cloud Shell before retrying. No VM changes made.'
    exit 2
  fi
done
ssh_vm() {
  local vm="$1" cmd="$2"
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet --command="$cmd"
}

echo '[1/7] VM states (all 8 must be RUNNING)'
list="$(gcloud compute instances list --project="$PROJECT" \
    --filter="zone:$ZONE" --format='value(name,status)' 2>&1)" || {
  echo "$list"; exit 3;
}
echo "$list"
for vm in vm-controller vm-spine1 vm-spine2 vm-leaf1 vm-leaf2 vm-client vm-web vm-attacker; do
  if ! printf '%s\n' "$list" | awk -v v="$vm" '$1==v && $2=="RUNNING"{found=1} END{exit !found}'; then
    echo "ERROR: $vm is not RUNNING (start it and retry)"; exit 4
  fi
done

echo '[2/7] Restore base Flow/Group and Client->Web HTTP'
bash "$HOME/restore-sdn-lab.sh"

echo '[3/7] Verify Attacker persistence (VNI2003, HTTP200)'
ssh_vm vm-attacker 'set -e; ip -4 addr show dev vx-attacker | grep -q "192.168.200.13/24"; code=$(curl --noproxy "*" --interface 192.168.200.13 --connect-timeout 5 --max-time 12 -sS -o /dev/null -w "%{http_code}" http://192.168.200.12:8080/); echo "ATTACKER_WEB_HTTP=$code"; test "$code" = 200'

echo '[4/7] Recreate standby VXLAN interfaces and OVS ports'
bash "$HOME/prepare-leaf-ha.sh"

echo '[5/7] Reapply standby ingress OpenFlow stage 1'
bash "$HOME/setup-leaf-ha-forwarding-stage1.sh"

echo '[6/7] Reapply ARP health addresses and Flow rules'
bash "$HOME/setup-leaf-health-arp.sh"

echo '[7/7] Recreate /32 monitor routes; check all four ARP paths'
bash "$HOME/verify-leaf-arp.sh"

echo '===================================================='
echo 'PASS: SDN BASELINE + STAGED LEAF-HA RESTORED'
echo 'NOTE: bond0 and automatic Leaf failover NOT configured.'
echo "Log: $LOG"
