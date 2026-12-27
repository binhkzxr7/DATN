#!/usr/bin/env bash
# Restore baseline OpenFlow forwarding for the SDN graduation lab.
# Run from Google Cloud Shell. Does not reboot VMs or modify VXLAN/underlay.
set -uo pipefail

PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
LOG="${HOME}/restore-sdn-lab-$(date -u +%Y%m%dT%H%M%SZ).log"
FAILED=0

# Keep a full transcript, including SSH errors, for troubleshooting.
exec > >(tee -a "$LOG") 2>&1
printf 'SDN lab restore | project=%s | zone=%s\nLog: %s\n' "$PROJECT" "$ZONE" "$LOG"

ssh_vm() {
  local vm="$1" command="$2"
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet --command="$command"
}

printf '\n[1/3] Controller readiness\n'
controller_command=$(cat <<'REMOTE'
set -u
if ! systemctl is-active --quiet opendaylight.service; then
  echo 'ERROR: opendaylight.service is not active'; exit 21
fi
for n in $(seq 1 60); do
  if sudo -n ss -ltn | grep -Eq '(^|[[:space:]])[^[:space:]]*:6653[[:space:]]' && \
     sudo -n ss -ltn | grep -Eq '(^|[[:space:]])[^[:space:]]*:8181[[:space:]]'; then
    echo 'PASS: ODL service and TCP 6653/8181 ready'; exit 0
  fi
  sleep 2
done
echo 'ERROR: ODL ports not ready within 120s'; exit 22
REMOTE
)
if ! ssh_vm vm-controller "$controller_command"; then
  echo 'STOP: Controller readiness failed; no OVS changes made.'
  exit 1
fi

# Remote script uses bash with inlined constants; base64 prevents nested-shell
# quoting and command-substitution bugs from the earlier version.
remote_restore=$(cat <<'REMOTE'
set -uo pipefail
vm="$(hostname -s)"
case "$vm" in
  vm-spine1) svc=sdn-spine1-flows.service; expected_flows=2; expected_groups=0; cookie=0x2001 ;;
  vm-spine2) svc=restore-sdn-flows.service; expected_flows=2; expected_groups=0; cookie=0x2002 ;;
  vm-leaf1)  svc=restore-sdn-flows.service; expected_flows=9; expected_groups=2; cookie=0x5001 ;;
  vm-leaf2)  svc=restore-sdn-flows.service; expected_flows=9; expected_groups=2; cookie=0x5002 ;;
  *) echo "ERROR: unexpected host $vm"; exit 31 ;;
esac

echo "Host=$vm service=$svc"
connected=false
for n in $(seq 1 30); do
  connected="$(sudo -n ovs-vsctl get Controller br-sdn is_connected 2>/dev/null || true)"
  [[ "$connected" == true ]] && break
  sleep 2
done
if [[ "$connected" != true ]]; then
  echo "ERROR: Controller not connected (is_connected=$connected)"; exit 32
fi
echo 'PASS: OpenFlow controller connected'

if ! sudo -n systemctl restart "$svc"; then
  echo "ERROR: restart failed for $svc"
  sudo -n journalctl -u "$svc" -n 15 --no-pager || true
  exit 33
fi
result="$(sudo -n systemctl show "$svc" -p Result --value 2>/dev/null || true)"
echo "Service result=$result"
if [[ "$result" != success ]]; then
  echo 'ERROR: service did not report success'; exit 34
fi

# Capture each dump as a separate checked operation; never suppress failures.
if ! flows="$(sudo -n ovs-ofctl -O OpenFlow13 dump-flows br-sdn 2>&1)"; then
  echo "ERROR: dump-flows failed: $flows"; exit 35
fi
if ! groups="$(sudo -n ovs-ofctl -O OpenFlow13 dump-groups br-sdn 2>&1)"; then
  echo "ERROR: dump-groups failed: $groups"; exit 36
fi
flow_count="$(printf '%s\n' "$flows" | awk '/cookie=/{n++} END{print n+0}')"
group_count="$(printf '%s\n' "$groups" | awk '/group_id=/{n++} END{print n+0}')"
printf 'Flow count=%s (expected >=%s); Group count=%s (expected >=%s)\n' \
  "$flow_count" "$expected_flows" "$group_count" "$expected_groups"
if (( flow_count < expected_flows || group_count < expected_groups )); then
  echo 'ERROR: baseline flow/group count not met'
  printf '%s\n%s\n' "$flows" "$groups"
  exit 37
fi

# Validate characteristic baseline rules, not only aggregate counts.
if ! printf '%s\n' "$flows" | grep -Fq "cookie=$cookie,"; then
  echo "ERROR: missing baseline cookie $cookie"; exit 38
fi
if [[ "$vm" == vm-leaf* ]]; then
  if ! printf '%s\n' "$groups" | grep -Eq 'group_id=10,type=select'; then
    echo 'ERROR: SELECT group 10 missing'; exit 39
  fi
  if ! printf '%s\n' "$groups" | grep -Eq 'group_id=20,type=ff'; then
    echo 'ERROR: FAST_FAILOVER group 20 missing'; exit 40
  fi
fi
echo "PASS: $vm baseline restored and verified"
REMOTE
)
# A single base64-encoded script is reused on all hosts.
payload="$(printf '%s' "$remote_restore" | base64 | tr -d '\n')"

printf '\n[2/3] Restore four OVS switches (Spine -> Leaf)\n'
for vm in vm-spine1 vm-spine2 vm-leaf1 vm-leaf2; do
  printf '\n----- %s -----\n' "$vm"
  if ssh_vm "$vm" "printf '%s' '$payload' | base64 -d | bash"; then
    echo "PASS: $vm"
  else
    echo "FAIL: $vm (details above)"
    FAILED=1
  fi
done

printf '\n[3/3] Verify Client -> Web\n'
client_command=$(cat <<'REMOTE'
set -u
if ! ping -n -I 192.168.200.11 -c 3 -W 2 192.168.200.12; then
  echo 'FAIL: ICMP Client -> Web'; exit 51
fi
code="$(curl --noproxy '*' --interface 192.168.200.11 --connect-timeout 5 \
  --max-time 10 -sS -o /dev/null -w '%{http_code}' http://192.168.200.12:8080/)" || {
  echo 'FAIL: HTTP connection'; exit 52;
}
echo "HTTP_STATUS=$code"
[[ "$code" == 200 ]] || { echo 'FAIL: expected HTTP 200'; exit 53; }
echo 'PASS: Client -> Web ICMP and HTTP'
REMOTE
)
if ! ssh_vm vm-client "$client_command"; then
  FAILED=1
fi

printf '\n==========================================\n'
if (( FAILED == 0 )); then
  echo 'SDN LAB: READY (baseline forwarding verified)'
  echo "Log: $LOG"
  exit 0
else
  echo 'SDN LAB: NOT READY (see failed steps above)'
  echo "Log: $LOG"
  exit 1
fi
