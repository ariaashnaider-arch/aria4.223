#!/bin/bash
set -euo pipefail
mkdir -p /data/awg
rm -f /data/awg/ready
while [[ ! -s /data/awg/server.conf ]]; do sleep 2; done
amneziawg-go -f awg0 &
awg_pid=$!
trap 'rm -f /data/awg/ready; ip link del awg0 2>/dev/null || true; wait "$awg_pid" 2>/dev/null || true' EXIT
for i in {1..30}; do
  if ip link show awg0 >/dev/null 2>&1; then break; fi
  sleep 1
done
ip link show awg0 >/dev/null
ip address add 10.77.0.1/24 dev awg0
ip link set mtu 1280 dev awg0
ip link set awg0 up
out_interface=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
[[ -n "$out_interface" ]]
iptables -C FORWARD -i awg0 -j ACCEPT 2>/dev/null || iptables -A FORWARD -i awg0 -j ACCEPT
iptables -C FORWARD -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -t nat -C POSTROUTING -s 10.77.0.0/24 -o "$out_interface" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.77.0.0/24 -o "$out_interface" -j MASQUERADE
last_hash=''
while kill -0 "$awg_pid" 2>/dev/null; do
  current_hash=$(sha256sum /data/awg/server.conf | cut -d' ' -f1)
  if [[ "$current_hash" != "$last_hash" ]]; then
    rm -f /data/awg/ready
    awg syncconf awg0 /data/awg/server.conf
    last_hash=$current_hash
  fi
  touch /data/awg/ready
  sleep 10
done
exit 1
