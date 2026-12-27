#!/usr/bin/env bash
# SDN LAB | synchronize conditional direct-host forwarding with Linux bond state.
# Execute from Google Cloud Shell. No automatic monitoring/failover is installed.
set -euo pipefail
PROJECT="${PROJECT:-project-d0227366-e7f0-4e39-b78}"
ZONE="${ZONE:-asia-southeast1-a}"
MODE="${1:-status}"
[[ "$MODE" == status || "$MODE" == apply ]] || { echo "Usage: $0 [status|apply]" >&2; exit 2; }
ssh_cmd() {
  local vm="$1" cmd="$2"
  gcloud compute ssh "$vm" --project="$PROJECT" --zone="$ZONE" \
    --tunnel-through-iap --quiet --command="$cmd"
}
get_active() {
  ssh_cmd "$1" 'set -e; cat /sys/class/net/bond0/bonding/active_slave'
}
CLIENT="$(get_active vm-client | tr -d '\r\n')"
WEB="$(get_active vm-web | tr -d '\r\n')"
case "$CLIENT" in vx-client) CLIENT_LEAF=1;; vx-client-bak) CLIENT_LEAF=2;; *) echo "Invalid Client bond active: $CLIENT" >&2; exit 1;; esac
case "$WEB" in vx-web) WEB_LEAF=2;; vx-web-bak) WEB_LEAF=1;; *) echo "Invalid Web bond active: $WEB" >&2; exit 1;; esac
echo "Client active=$CLIENT (Leaf$CLIENT_LEAF); Web active=$WEB (Leaf$WEB_LEAF)"
if [[ "$MODE" == status ]]; then
  echo 'STATUS ONLY: no Flow changes.'
  for leaf in vm-leaf1 vm-leaf2; do
    echo "--- $leaf conditional flows ---"
    ssh_cmd "$leaf" "sudo ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep -E 'cookie=0x6e11|cookie=0x6e12' || true"
  done
  exit 0
fi
# Reject untested topology in which BOTH hosts are on their respective backup leaf.
if [[ "$CLIENT_LEAF" == 2 && "$WEB_LEAF" == 1 ]]; then
  echo 'REFUSED: simultaneous cross-backup case is not yet validated. No changes made.' >&2
  exit 1
fi
# Each leaf checks its actual ports; never use hard-coded ofport numbers.
install_leaf() {
  local vm="$1" enabled="$2" clientif="$3" webif="$4" cookie="$5"
  local remote="set -eu
BR=br-sdn
C=\$(sudo ovs-vsctl get Interface $clientif ofport)
W=\$(sudo ovs-vsctl get Interface $webif ofport)
case \"\$C:\$W\" in *-1*|*\[\]*|*\[\[\]* ) echo 'Invalid ofport' >&2; exit 1;; esac
[[ \$C =~ ^[0-9]+\$ ]] && [[ \$W =~ ^[0-9]+\$ ]] || { echo 'Bad ofport' >&2; exit 1; }
# Only manage flows owned by this script.
sudo ovs-ofctl -O OpenFlow13 del-flows \$BR 'cookie=$cookie/-1'
if [[ '$enabled' == yes ]]; then
  sudo ovs-ofctl -O OpenFlow13 add-flow \$BR 'cookie=$cookie,priority=490,arp,in_port='\$C',arp_tpa=192.168.200.12,actions=output:'\$W
  sudo ovs-ofctl -O OpenFlow13 add-flow \$BR 'cookie=$cookie,priority=490,ip,in_port='\$C',nw_dst=192.168.200.12,actions=output:'\$W
  sudo ovs-ofctl -O OpenFlow13 add-flow \$BR 'cookie=$cookie,priority=490,arp,in_port='\$W',arp_tpa=192.168.200.11,actions=output:'\$C
  sudo ovs-ofctl -O OpenFlow13 add-flow \$BR 'cookie=$cookie,priority=490,ip,in_port='\$W',nw_dst=192.168.200.11,actions=output:'\$C
fi
sudo ovs-ofctl -O OpenFlow13 dump-flows \$BR | grep 'cookie=$cookie' || true"
  ssh_cmd "$vm" "bash -c $(printf '%q' "$remote")"
}
if [[ "$CLIENT_LEAF" == 1 && "$WEB_LEAF" == 1 ]]; then
  L1=yes; L2=no
elif [[ "$CLIENT_LEAF" == 2 && "$WEB_LEAF" == 2 ]]; then
  L1=no; L2=yes
else
  L1=no; L2=no
fi
# Note: changing flows is non-atomic across the two independent leaves.
install_leaf vm-leaf1 "$L1" vx-client vx-web-bak 0x6e11
install_leaf vm-leaf2 "$L2" vx-client-bak vx-web 0x6e12
echo 'PASS: conditional flows synced with currently observed bond active slaves.'
echo 'NOTE: This is a manual sync, not automatic leaf failure detection.'
